import Foundation
import Marfa
import Observation

/// Something about PadPad's Marfa that the person needs to know, worded by PadPad, never by the server or the system.
enum PadMarfaProblem: Equatable {
    /// The server speaks another version of Marfa's contract than this PadPad.
    case needsUpdate
    /// The server is older than this PadPad works with.
    case serverTooOld
    /// The sign-in ended or the server refused it. Writes wait in the queue until the person signs in again.
    case signedOut
    /// The copy on this Mac can't be opened. Setting it aside keeps every write.
    case storeDamaged
    /// The sign-in can't write the pads' type, or the server doesn't know it.
    case typeNotAllowed
    /// The server refused a pad's last change. The pad keeps its text.
    case refused
    /// Anything else that stopped PadPad from using Marfa.
    case unavailable

    init?(_ error: any Error) {
        guard let error = error as? MarfaError else {
            self = .unavailable
            return
        }
        if error.isOffline || error.isTransient { return nil }
        switch error {
        case .contractMismatch: self = .needsUpdate
        case .serverTooOld: self = .serverTooOld
        case .storeDamaged, .wrongSchema, .unsentDiffers: self = .storeDamaged
        case .signedOut, .unauthorized: self = .signedOut
        case .unknownType, .forbidden: self = .typeNotAllowed
        case .canceled, .closed, .keyChanging, .hydrationIncomplete: return nil
        default: self = error.isKeyRefusal ? .signedOut : .unavailable
        }
    }

    var message: PadMessage {
        switch self {
        case .needsUpdate: PadMessage(text: "PadPad needs an update to work with this Marfa.", hint: "Your pads are kept on this Mac.")
        case .serverTooOld: PadMessage(text: "This Marfa needs an update to work with PadPad.", hint: "Your pads are kept on this Mac.")
        case .signedOut: PadMessage(text: "PadPad is signed out of Marfa.", hint: "Sign in again to send your pads.")
        case .storeDamaged: PadMessage(text: "PadPad can’t open its copy of Marfa.", hint: "Your pads are kept on this Mac.")
        case .typeNotAllowed: PadMessage(text: "PadPad can’t keep pads as this type.", hint: "Choose another type in Settings.")
        case .refused: PadMessage(text: "Marfa didn’t accept this pad’s last change.", hint: "Your text is still here.")
        case .unavailable: PadMessage(text: "PadPad can’t reach Marfa right now.", hint: "Your pads are kept on this Mac.")
        }
    }
}

/// PadPad's one working copy of a Marfa: opened with the sign-in's server, hydrated with the granted types in the
/// background, and followed while signed in. Writes land in the copy's queue at once and reach the server when it
/// answers, so nothing waits on the network to type, close, clear or quit.
@MainActor
@Observable
final class PadMarfaLibrary {
    /// Opens the working copy. Tests hand back `WorkingCopy.fake`.
    typealias Opener = @Sendable (_ store: URL, _ server: Server) async throws -> WorkingCopy
    /// Fills the copy with `types`, in both tiers.
    typealias Hydrator = @Sendable (_ copy: WorkingCopy, _ types: [String]) async throws -> Void
    /// Sends what the copy's queue holds.
    typealias Drainer = @Sendable (_ copy: WorkingCopy) async -> Void

    /// What a closed store holds that the server hasn't taken, and the removal that loses exactly that.
    struct Unsent: Sendable {
        /// The pads the writes change.
        let pads: Int
        let writes: Int
        let remove: @Sendable () async throws -> Void
    }

    /// The store's unsent writes, its removal and setting it aside, which tests can follow.
    struct StoreFiles: Sendable {
        var unsent: @Sendable (URL) async throws -> Unsent
        var setAside: @Sendable (URL) async throws -> Void

        static let system = StoreFiles(
            unsent: { store in
                let unsent = try await WorkingCopy.unsentWrites(in: store)
                let items = Set(unsent.writes.map { $0.itemId ?? $0.id })
                return Unsent(pads: items.count, writes: unsent.writes.count,
                              remove: {
                                  guard FileManager.default.fileExists(atPath: store.path) else { return }
                                  try await WorkingCopy.remove(store: store, confirming: unsent)
                              })
            },
            setAside: { _ = try await WorkingCopy.setAsideDamaged(store: $0) })
    }

    let settings: PadMarfaSettings
    let signIns: any PadSignIns
    let store: URL
    private(set) var copy: WorkingCopy?
    private(set) var connection: CopyConnection?
    private(set) var problem: PadMarfaProblem? {
        didSet { if let problem, problem != oldValue { onProblem?(problem) } }
    }
    /// Whether a sign-in is kept for the server in Settings.
    private(set) var isSignedIn = false
    /// Whether a hydration finished since the copy opened. Until then the copy may not know the pads' type yet.
    private(set) var hasHydrated = false

    /// Called with every change the copy tells, after the library handled it.
    @ObservationIgnored var onChange: (@MainActor (Change) -> Void)?
    /// Called once each time a new problem appears.
    @ObservationIgnored var onProblem: (@MainActor (PadMarfaProblem) -> Void)?
    /// Called when the copy opens, so a pad can send what waited for it.
    @ObservationIgnored var onOpen: (@MainActor () -> Void)?
    /// Called when a hydration finishes, so a pad can send what the copy couldn't take before it knew the type.
    @ObservationIgnored var onHydrate: (@MainActor () -> Void)?
    /// Called after a sign-out removed the copy, so the open pad becomes a local draft.
    @ObservationIgnored var onSignedOut: (@MainActor () -> Void)?

    @ObservationIgnored private let opener: Opener
    @ObservationIgnored private let hydrator: Hydrator
    @ObservationIgnored private let drainer: Drainer
    @ObservationIgnored private let files: StoreFiles
    @ObservationIgnored private var opening: Task<WorkingCopy?, Never>?
    @ObservationIgnored private var following: [Task<Void, Never>] = []
    @ObservationIgnored private var hydrating: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    static var defaultStore: URL {
        URL.applicationSupportDirectory.appending(path: "Marfa", directoryHint: .isDirectory)
            .appending(path: "copy.sqlite", directoryHint: .notDirectory)
    }

    init(settings: PadMarfaSettings, signIns: any PadSignIns = SystemPadSignIns(), store: URL = PadMarfaLibrary.defaultStore,
         files: StoreFiles = .system,
         opener: @escaping Opener = { store, server in
             try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
             return try await WorkingCopy.open(store: store, server: server, ifRefused: .replace)
         },
         hydrator: @escaping Hydrator = { _ = try await $0.hydrate(types: $1, tier: .all) },
         drainer: @escaping Drainer = { _ = try? await $0.queue.drain() }) {
        self.settings = settings
        self.signIns = signIns
        self.store = store
        self.files = files
        self.opener = opener
        self.hydrator = hydrator
        self.drainer = drainer
    }

    /// Whether the quick pad keeps its pads in Marfa now.
    var keepsPads: Bool { settings.destination != .off && isSignedIn }

    /// Opens the copy if a sign-in is kept for the server in Settings. Reads the keychain, so the app calls it once at
    /// launch, and again after a sign-in.
    func start() {
        guard copy == nil, opening == nil, let address = settings.serverURL else { return }
        let server: Server?
        do {
            server = try signIns.server(at: address)
        } catch {
            problem = .signedOut
            isSignedIn = false
            return
        }
        guard let server else {
            isSignedIn = false
            return
        }
        isSignedIn = true
        generation += 1
        let generation = generation
        let store = store
        let opener = opener
        opening = Task { [weak self] in
            do {
                let copy = try await opener(store, server)
                guard let self, self.generation == generation else {
                    await copy.close()
                    return nil
                }
                self.didOpen(copy)
                return copy
            } catch {
                guard let self, self.generation == generation else { return nil }
                self.opening = nil
                self.problem = PadMarfaProblem(error) ?? .unavailable
                return nil
            }
        }
    }

    /// Signs in through the browser, asking to write the pads' type, then opens the copy with the new sign-in.
    /// Throws a `PadSignInOutcome`.
    func signInWithBrowser() async throws {
        guard let address = settings.serverURL else { throw PadSignInOutcome.notMarfa }
        do {
            try await signIns.signInWithBrowser(to: address, type: settings.type)
        } catch {
            throw PadSignInOutcome(error)
        }
        await restart()
    }

    /// Starts a sign-in the person approves with a code on any device. Its `finish` opens the copy with the new
    /// sign-in. Both throw a `PadSignInOutcome`.
    func startCodeSignIn() async throws -> PadCodeSignIn {
        guard let address = settings.serverURL else { throw PadSignInOutcome.notMarfa }
        let started: PadCodeSignIn
        do {
            started = try await signIns.startCodeSignIn(to: address, type: settings.type)
        } catch {
            throw PadSignInOutcome(error)
        }
        return PadCodeSignIn(code: started.code, address: started.address, completeAddress: started.completeAddress,
                             expiresAt: started.expiresAt, finish: { [weak self] in
                                 do {
                                     try await started.finish()
                                 } catch {
                                     throw PadSignInOutcome(error)
                                 }
                                 await self?.restart()
                             })
    }

    /// Opens the copy again with the sign-in kept now. The queue stays in the store.
    private func restart() async {
        await closeCopy()
        problem = nil
        start()
    }

    /// The open copy, waiting for it while it opens. Nil while signed out or when it couldn't open.
    func workingCopy() async -> WorkingCopy? {
        if let copy { return copy }
        return await opening?.value
    }

    private func didOpen(_ copy: WorkingCopy) {
        self.copy = copy
        let changes = copy.changes()
        let updates = copy.updates()
        following = [
            Task { [weak self] in
                for await change in changes {
                    guard let self else { return }
                    self.handle(change)
                }
            },
            Task { [weak self] in
                for await update in updates {
                    guard let self else { return }
                    self.handle(update)
                }
            },
        ]
        hydrate()
        drainSoon()
        onOpen?()
    }

    private func handle(_ change: Change) {
        switch change.origin {
        case .stopped(let error), .queueNotDrained(let error):
            if let found = PadMarfaProblem(error) { problem = found }
        case .serverReachable, .queueDrained:
            if problem != .storeDamaged { problem = nil }
        case .refreshed(.hydrated):
            hasHydrated = true
        default:
            break
        }
        onChange?(change)
    }

    private func handle(_ update: CopyUpdate) {
        connection = update.connection
        switch update.connection {
        case .needsHydration: hydrate()
        case .keyRefused: problem = .signedOut
        case .stopped(let error): if let found = PadMarfaProblem(error) { problem = found }
        case .following: if problem != .storeDamaged { problem = nil }
        default: break
        }
    }

    /// The types the copy holds: those the sign-in reaches by name, and always the pads' type.
    var heldTypes: [String] {
        var types = settings.serverURL.flatMap { try? signIns.scopes(at: $0) }.map { SystemPadSignIns.types(in: $0) } ?? []
        if !types.contains(settings.type) { types.insert(settings.type, at: 0) }
        return types
    }

    /// Whether the kept sign-in cannot write the pads' type, so the person must sign in again with it.
    var grantLacksType: Bool {
        guard let address = settings.serverURL, let scopes = try? signIns.scopes(at: address) else { return false }
        return SystemPadSignIns.lacks(settings.type, in: scopes)
    }

    private func hydrate() {
        guard hydrating == nil, let copy else { return }
        let types = heldTypes
        let hydrator = hydrator
        hydrating = Task { [weak self] in
            do {
                try await hydrator(copy, types)
                self?.hasHydrated = true
                self?.onHydrate?()
            } catch {
                if let found = PadMarfaProblem(error) { self?.problem = found }
            }
            self?.hydrating = nil
        }
    }

    /// Asks the copy to send what its queue holds, without waiting. The copy drains again by itself when the server
    /// answers after it couldn't.
    func drainSoon() {
        guard let copy else { return }
        let drainer = drainer
        Task.detached { await drainer(copy) }
    }

    /// The fields a type keeps its title and text in, from the catalog, else Marfa's usual names.
    func fields(for type: String) async -> (title: String, body: String) {
        guard let copy, let itemType = try? await copy.catalog.itemType(type) else { return ("title", "body") }
        return (itemType.titleField ?? "title", itemType.bodyField ?? "body")
    }

    /// PadPad's pads: items of the pads' type that carry PadPad's tag, in either tier.
    func pads() async throws -> [Item] {
        guard let copy = await workingCopy() else { return [] }
        return try await copy.items.list(ListFilters(types: [settings.type], tags: [settings.tag])).rows
    }

    /// PadPad's pads that match `query`.
    func searchPads(_ query: String) async throws -> [Item] {
        guard let copy = await workingCopy() else { return [] }
        return try await copy.search(query, filters: SearchFilters(types: [settings.type], tags: [settings.tag]))
            .rows.map(\.item)
    }

    /// Reopens one of PadPad's pads. An item without PadPad's tag is not one of its pads.
    func pad(_ id: String) async throws -> Item? {
        guard let copy = await workingCopy(), let item = try await copy.items.get(id),
              item.type == settings.type, item.tags.contains(settings.tag) else { return nil }
        return item
    }

    enum SignOutResult: Equatable {
        case signedOut
        /// The person kept the copy and its unsent changes.
        case kept
        /// A step failed. The copy opens again with every write it held.
        case failed
    }

    /// Signs out: reads the writes the server hasn't taken, asks the person when there are some, ends the sign-in, and
    /// removes the copy, losing exactly the writes shown.
    func signOut(confirming confirm: @MainActor (_ pads: Int) async -> Bool) async -> SignOutResult {
        guard let address = settings.serverURL else { return .signedOut }
        // The store's unsent writes can't be read while an open copy writes it.
        await closeCopy()
        let unsent: Unsent
        do {
            unsent = try await files.unsent(store)
        } catch {
            problem = PadMarfaProblem(error) ?? .unavailable
            start()
            return .failed
        }
        if unsent.writes > 0, !(await confirm(unsent.pads)) {
            start()
            return .kept
        }
        do {
            _ = try await signIns.signOut(of: address)
        } catch {
            start()
            return .failed
        }
        isSignedIn = false
        do {
            try await unsent.remove()
        } catch {
            problem = PadMarfaProblem(error) ?? .unavailable
            return .failed
        }
        problem = nil
        onSignedOut?()
        return .signedOut
    }

    /// Sets a copy that can't be opened aside, keeping every write it holds, and opens a new one.
    func setAsideDamagedCopy() async {
        await closeCopy()
        do {
            try await files.setAside(store)
        } catch {
            problem = PadMarfaProblem(error) ?? .unavailable
            return
        }
        problem = nil
        start()
    }

    /// Signs out for Reset App, then restores every Marfa setting.
    func reset(confirming confirm: @MainActor (_ pads: Int) async -> Bool) async -> SignOutResult {
        let result = await signOut(confirming: confirm)
        if result == .signedOut { settings.reset() }
        return result
    }

    private func closeCopy() async {
        generation += 1
        let copy = await opening?.value ?? copy
        opening = nil
        for task in following { task.cancel() }
        following = []
        hydrating?.cancel()
        hydrating = nil
        self.copy = nil
        connection = nil
        hasHydrated = false
        await copy?.close()
    }
}
