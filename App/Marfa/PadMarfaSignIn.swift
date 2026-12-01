import AppKit
import AuthenticationServices
import Foundation
import Marfa

/// The sign-in PadPad keeps for a Marfa server, and the steps that make and end one. `SystemPadSignIns`, over the
/// package's `Authorization`, is the one that ships; tests give it an in-memory keychain, or script a sign-in that
/// hands back a key's `Server`.
protocol PadSignIns: Sendable {
    /// The server to make calls to with the sign-in kept for `address`: nil where none is kept or it has ended.
    func server(at address: URL) throws -> Server?

    /// The scopes the kept sign-in holds, as the owner approved them: nil where none is kept or it has ended, or the
    /// server came from a key, whose reach PadPad cannot read.
    func scopes(at address: URL) throws -> [String]?

    /// Signs in through the system's web authentication session over PadPad's window, asking to write `type`. Returns
    /// the scopes asked for that the owner's approval left out.
    @MainActor func signInWithBrowser(to address: URL, type: String) async throws -> [String]

    /// Starts a device sign-in: the person approves it with a code on any device. It asks for what the browser asks for.
    func startCodeSignIn(to address: URL, type: String) async throws -> PadCodeSignIn

    /// Forgets the sign-in on this Mac and ends it at the server.
    func signOut(of address: URL) async throws -> SignOutOutcome
}

extension PadSignIns {
    /// What PadPad asks the owner to approve: writing the pads' type, which includes reading it. Every credential reads
    /// the list of types, and the package adds `offline_access`.
    static func scopes(for type: String) -> [String] { ["\(type):write"] }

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
            case .notSignedIn, .otherServer, .noRedirect, .keptSignInChanged: self = .failed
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

    private static func isHTTPStatus(_ code: String) -> Bool {
        guard code.hasPrefix("http_") else { return false }
        let status = code.dropFirst("http_".count)
        return !status.isEmpty && status.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// There was no window to show the browser's sign-in over.
struct PadNoSignInWindow: Error {}

/// The package's sign-in, kept in the keychain under PadPad's bundle identifier, so PadPad Dev never reads or replaces
/// PadPad's sign-in.
struct SystemPadSignIns: PadSignIns {
    static let clientName = "PadPad"

    let service: String
    /// The scheme the browser returns the approval to, which `Info.plist` claims.
    let scheme: String
    let keychain: Keychain
    let anchor: @MainActor @Sendable () -> NSWindow?

    init(bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "me.cyzr.pad",
         keychain: Keychain = .system,
         anchor: @escaping @MainActor @Sendable () -> NSWindow? = {
             NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible }
         }) {
        service = bundleIdentifier
        scheme = bundleIdentifier
        self.keychain = keychain
        self.anchor = anchor
    }

    var redirectAddress: String { scheme + ":/signed-in" }

    func authorization(for address: URL, type: String = PadMarfaSettings.defaultType) throws -> Authorization {
        let client = Authorization.Client(name: Self.clientName, redirect: URL(string: redirectAddress),
                                          scopes: Self.scopes(for: type))
        return try Authorization(server: address, client: client, keychain: keychain, service: service)
    }

    func server(at address: URL) throws -> Server? {
        guard let credential = try authorization(for: address).credential() else { return nil }
        do {
            return try Server(url: address, credential: credential)
        } catch SignInError.notSignedIn {
            return nil
        }
    }

    func scopes(at address: URL) throws -> [String]? {
        try authorization(for: address).credential()?.scopes
    }

    @MainActor func signInWithBrowser(to address: URL, type: String) async throws -> [String] {
        guard let window = anchor() else { throw PadNoSignInWindow() }
        return try await authorization(for: address, type: type).signIn(presentingFrom: window).scopesLeftOut
    }

    func startCodeSignIn(to address: URL, type: String) async throws -> PadCodeSignIn {
        let started = try await authorization(for: address, type: type).startDeviceSignIn()
        return PadCodeSignIn(code: started.userCode, address: started.verificationURL,
                             completeAddress: started.verificationURLComplete, expiresAt: started.expiresAt,
                             finish: { try await started.credential().scopesLeftOut })
    }

    func signOut(of address: URL) async throws -> SignOutOutcome {
        try await authorization(for: address).signOut()
    }
}
