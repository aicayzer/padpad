import AppKit
import AuthenticationServices
import Foundation
import Marfa
import MarfaAPI

/// The sign-in PadPad keeps for a Marfa server, and the steps that make and end one. `SystemPadSignIns`, over the
/// package's `Authorization`, is the one that ships; tests give it an in-memory keychain, or script a sign-in that
/// hands back a key's `Server`.
protocol PadSignIns: Sendable {
    /// The server to make calls to with the sign-in kept for `address`: nil where none is kept or it has ended.
    func server(at address: URL) throws -> Server?

    /// The scopes the kept sign-in holds, as the owner approved them: nil where none is kept or it has ended, or the
    /// server came from a key, whose reach PadPad cannot read.
    func scopes(at address: URL) throws -> [String]?

    /// Signs in through the system's web authentication session over PadPad's window, asking for `scopes`. Returns the
    /// scopes asked for that the owner's approval left out.
    @MainActor func signInWithBrowser(to address: URL, scopes: [String]) async throws -> [String]

    /// Starts a device sign-in, asking for `scopes`: the person approves it with a code on any device.
    func startCodeSignIn(to address: URL, scopes: [String]) async throws -> PadCodeSignIn

    /// Forgets the sign-in on this Mac and ends it at the server.
    func signOut(of address: URL) async throws -> SignOutOutcome

    /// The name the owner gave themselves, where the sign-in kept for `address` lets PadPad read it. Nil otherwise, or
    /// when Marfa can't be reached.
    func name(at address: URL) async -> String?

    /// Whether `address` answers as a Marfa that is set up, for the tick beside it while it is typed.
    func answers(at address: URL) async -> Bool

    /// Whether a key from the environment stands in for every sign-in, so none is kept, started or ended.
    var usesKey: Bool { get }
}

extension PadSignIns {
    /// What PadPad asks the owner to approve: writing the notes' type, which includes reading it, every write scope in
    /// `kept`, and reading the owner's name for the account row. A sign-in replaces the one kept for the server, so
    /// asking again for what that one writes keeps pads, notes and queued writes of a type chosen before writable.
    /// Every credential reads the list of types, and the package adds `offline_access`.
    static func scopes(for type: String, keeping kept: [String] = []) -> [String] {
        var scopes = ["\(type):write"]
        for scope in kept where scope.hasSuffix(":write") && !scopes.contains(scope) { scopes.append(scope) }
        return scopes + [nameScope]
    }

    /// Reading the owner's name, which Settings shows beside the address.
    static var nameScope: String { "profile.name:read" }

    /// Whether a sign-in holding `scopes` cannot write `type`, so choosing that type needs a new sign-in.
    static func lacks(_ type: String, in scopes: [String]) -> Bool {
        !scopes.contains { scope in
            guard scope.hasSuffix(":write") else { return false }
            let reach = scope.dropLast(":write".count)
            if reach == "*" || reach == type { return true }
            return reach.hasSuffix(".*") && type.hasPrefix(reach.dropLast())
        }
    }

    /// The item types a sign-in holding `scopes` reaches by name, which is what PadPad's copy holds.
    static func types(in scopes: [String]) -> [String] {
        var types: [String] = []
        for scope in scopes {
            guard let colon = scope.lastIndex(of: ":") else { continue }
            let reach = String(scope[..<colon])
            let level = scope[scope.index(after: colon)...]
            guard level == "write" || level == "read", !reach.contains("*"), !types.contains(reach),
                  reach.contains("."), !reach.hasPrefix("metadata."), !reach.hasPrefix("profile."),
                  !reach.hasPrefix("edge.") else { continue }
            types.append(reach)
        }
        return types
    }
}

/// A device sign-in waiting for the person to approve it on another device.
struct PadCodeSignIn: Sendable {
    /// What the person types on the approval page.
    let code: String
    /// The approval page.
    let address: URL
    /// The approval page with the code filled in, where the server gives one.
    let completeAddress: URL?
    let expiresAt: Date
    /// Waits until the person decides, then keeps the sign-in and returns the scopes asked for that the approval left
    /// out. Cancel the task to stop waiting.
    let finish: @Sendable () async throws -> [String]
}

/// Why a sign-in did not finish, in terms PadPad words itself. No case carries what the package, the system or the
/// server said.
enum PadSignInOutcome: Error, Hashable, Sendable {
    /// The person closed the browser or stopped waiting for the code.
    case canceled
    /// The person declined to approve PadPad.
    case denied
    /// The code stopped working before the person approved it.
    case expired
    /// The server refused the sign-in.
    case refused
    /// The server could not be reached.
    case unreachable
    /// The sign-in did not finish and the package could not say why.
    case couldNotFinish
    /// The address answered, but not as a Marfa server.
    case notMarfa
    /// The approval that came back was not for this sign-in or not from this server, so it was not used.
    case notVerified
    /// Another process held the sign-in too long for the approval to be kept.
    case inUse
    /// The keychain would not keep or give the sign-in.
    case keychain
    /// PadPad had no window to show the server's page over.
    case noWindow
    /// Anything else that stopped the sign-in.
    case failed
    /// The sign-in finished but doesn't let PadPad write the notes' type.
    case typeNotGranted
    /// The owner's approval left out these scopes, which PadPad needs.
    case scopesLeftOut([String])
    /// `MARFA_API_URL` and `MARFA_API_KEY` stand in for a sign-in, so PadPad signs in to no other server.
    case keyOnly

    init(_ error: any Error) {
        if let outcome = error as? PadSignInOutcome {
            self = outcome
        } else if error is CancellationError {
            self = .canceled
        } else if let error = error as? SignInError {
            switch error {
            case .canceled: self = .canceled
            case .denied: self = .denied
            case .expired: self = .expired
            case .unavailable: self = .couldNotFinish
            case .discoveryTransport: self = .unreachable
            case .heldElsewhere: self = .inUse
            // The package words a reply that was no OAuth error, such as a web page, as `http_<status>`.
            case .refused(let code, _): self = Self.isHTTPStatus(code) ? .notMarfa : .refused
            case .stateMismatch, .issuerMismatch: self = .notVerified
            case .notAServer, .unreadable: self = .notMarfa
            case .notSignedIn, .otherServer, .noRedirect, .keptSignInChanged, .invalidSoftwareId: self = .failed
            }
        } else if let error = error as? ASWebAuthenticationSessionError {
            switch error.code {
            case .canceledLogin: self = .canceled
            case .presentationContextNotProvided, .presentationContextInvalid: self = .noWindow
            @unknown default: self = .failed
            }
        } else if error is PadNoSignInWindow {
            self = .noWindow
        } else if error is Keychain.Failure {
            self = .keychain
        } else if error is URLError {
            self = .unreachable
        } else {
            self = .failed
        }
    }

    /// What the Sign In sheet says. Nil when the person stopped the sign-in themselves.
    var message: String? {
        switch self {
        case .canceled: nil
        case .denied: "Marfa didn’t allow PadPad to sign in."
        case .expired: "The sign-in code expired. Try again."
        case .refused: "Marfa refused the sign-in. Try again."
        case .unreachable: "PadPad can’t reach this address."
        case .couldNotFinish, .failed: "The sign-in didn’t finish. Try again."
        case .notMarfa: "That address isn’t a Marfa server."
        case .notVerified: "PadPad couldn’t verify the sign-in, so it wasn’t used. Try again."
        case .inUse: "Another app was using the sign-in. Try again."
        case .keychain: "PadPad couldn’t keep the sign-in in your keychain."
        case .noWindow: "PadPad couldn’t show the sign-in page. Try again."
        case .keyOnly: "PadPad is using the Marfa key it was started with, so it can’t sign in to another address."
        case .typeNotGranted: "Marfa allowed PadPad less than it needs to keep your notes. Sign in again and allow everything PadPad asks for."
        case .scopesLeftOut(let scopes):
            // The words the pads show for the same approval.
            PadMarfaProblem.scopesLeftOut(scopes).message.sentences
        }
    }

    private static func isHTTPStatus(_ code: String) -> Bool {
        guard code.hasPrefix("http_") else { return false }
        let status = code.dropFirst("http_".count)
        return !status.isEmpty && status.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// There was no window to show the browser's sign-in over.
struct PadNoSignInWindow: Error {}

/// The package's sign-in, kept in the keychain under PadPad's bundle identifier, so PadPad Dev never reads or replaces
/// PadPad's sign-in. `MARFA_API_URL` and `MARFA_API_KEY` in the environment stand in for it: the key is the sign-in for
/// that server, no other server has one, and the keychain is never read or written.
struct SystemPadSignIns: PadSignIns {
    static let clientName = "PadPad"

    let service: String
    /// The scheme the browser returns the approval to, which `Info.plist` claims.
    let scheme: String
    let keychain: Keychain
    let anchor: @MainActor @Sendable () -> NSWindow?
    let environment: [String: String]

    init(bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "me.cyzr.pad",
         keychain: Keychain = .system,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         anchor: @escaping @MainActor @Sendable () -> NSWindow? = {
             NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible }
         }) {
        service = bundleIdentifier
        scheme = bundleIdentifier
        self.keychain = keychain
        self.environment = environment
        self.anchor = anchor
    }

    /// The server the environment's key reaches, or nil when the environment names none. Throws when it names one only
    /// in part, so a run meant to keep the keychain out never falls back to it.
    private func keyServer() throws -> Server? {
        try Server.fromEnvironment(environment)
    }

    var usesKey: Bool { (try? keyServer()) != nil }

    private static func same(_ server: Server, _ address: URL) -> Bool {
        func trimmed(_ url: URL) -> String {
            var text = url.absoluteString.lowercased()
            while text.hasSuffix("/") { text.removeLast() }
            return text
        }
        return trimmed(server.url) == trimmed(address)
    }

    var redirectAddress: String { scheme + ":/signed-in" }

    func authorization(for address: URL,
                       scopes: [String] = Self.scopes(for: PadMarfaSettings.defaultType)) throws -> Authorization {
        let client = Authorization.Client(name: Self.clientName, redirect: URL(string: redirectAddress), scopes: scopes)
        return try Authorization(server: address, client: client, keychain: keychain, service: service)
    }

    func server(at address: URL) throws -> Server? {
        if let key = try keyServer() { return Self.same(key, address) ? key : nil }
        guard let credential = try authorization(for: address).credential() else { return nil }
        do {
            return try Server(url: address, credential: credential)
        } catch SignInError.notSignedIn {
            return nil
        }
    }

    func scopes(at address: URL) throws -> [String]? {
        if try keyServer() != nil { return nil }
        return try authorization(for: address).credential()?.scopes
    }

    @MainActor func signInWithBrowser(to address: URL, scopes: [String]) async throws -> [String] {
        if try keyServer() != nil { throw PadSignInOutcome.keyOnly }
        guard let window = anchor() else { throw PadNoSignInWindow() }
        return try await authorization(for: address, scopes: scopes).signIn(presentingFrom: window).scopesLeftOut
    }

    func startCodeSignIn(to address: URL, scopes: [String]) async throws -> PadCodeSignIn {
        if try keyServer() != nil { throw PadSignInOutcome.keyOnly }
        let started = try await authorization(for: address, scopes: scopes).startDeviceSignIn()
        return PadCodeSignIn(code: started.userCode, address: started.verificationURL,
                             completeAddress: started.verificationURLComplete, expiresAt: started.expiresAt,
                             finish: { try await started.credential().scopesLeftOut })
    }

    func signOut(of address: URL) async throws -> SignOutOutcome {
        if try keyServer() != nil { return .nothingKept }
        return try await authorization(for: address).signOut()
    }

    func name(at address: URL) async -> String? {
        guard let signedIn = try? server(at: address),
              let name = try? await MarfaAPI.Client(signedIn, timeout: .seconds(10)).getProfile().ok.body.json.name
        else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func answers(at address: URL) async -> Bool {
        guard let health = try? await Server(url: address, key: "").health(timeout: .seconds(5)) else { return false }
        return health.claimed != false && health.status != .down
    }
}
