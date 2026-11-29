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
    /// The copy on this Mac can't be opened, even after setting it aside.
    case storeDamaged
    /// The copy on this Mac was damaged, so PadPad set it aside and made a new one. `keptEverything` is false when
    /// some unsent writes couldn't be read; they stay in the copy set aside. `waiting` counts the writes the new copy
    /// holds but can't send until a person releases them.
    case copySetAside(keptEverything: Bool, waiting: Int)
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
        case .copySetAside(let keptEverything, let waiting):
            PadMessage(text: "PadPad replaced a damaged copy of Marfa.", hint: Self.setAsideHint(keptEverything, waiting))
        case .typeNotAllowed: PadMessage(text: "PadPad can’t keep pads as this type.", hint: "Choose another type in Settings.")
        case .refused: PadMessage(text: "Marfa didn’t accept this pad’s last change.", hint: "Your text is still here.")
        case .unavailable: PadMessage(text: "PadPad can’t reach Marfa right now.", hint: "Your pads are kept on this Mac.")
        }
    }

    private static func setAsideHint(_ keptEverything: Bool, _ waiting: Int) -> String {
        let changes = waiting == 1 ? "1 unsent change" : "\(waiting) unsent changes"
        switch (keptEverything, waiting) {
        case (true, 0): return "Your unsent changes were kept."
        case (true, _): return "\(changes) can’t be sent from PadPad. \(waiting == 1 ? "It stays" : "They stay") on this Mac."
        case (false, 0): return "Some unsent changes couldn’t be read. The damaged copy is still on this Mac."
        case (false, _):
            return "Some unsent changes couldn’t be read, and \(changes) can’t be sent from PadPad. "
                + "The damaged copy is still on this Mac."
        }
    }
}

/// The server's answer to one of the copy's queued writes, heard from the copy's changes, a drain's report or the
/// queue itself.
struct PadMarfaAnswer: Equatable, Sendable {
    let id: String
    let kind: WriteKind
    let itemID: String?
    /// Nil while the server hasn't answered.
    let verdict: Verdict?

    init(id: String, kind: WriteKind, itemID: String?, verdict: Verdict?) {
        self.id = id
        self.kind = kind
        self.itemID = itemID
        self.verdict = verdict
    }

    init(_ answer: DrainVerdict) {
        self.init(id: answer.id, kind: answer.kind, itemID: answer.itemId, verdict: answer.verdict)
    }

    init(_ write: QueuedWrite) {
        self.init(id: write.id, kind: write.kind, itemID: write.itemId, verdict: write.verdict)
    }

    /// Whether the server settled the write. An unanswered write and a blocked one may still change the item.
    var isSettled: Bool {
        switch verdict {
        case nil, .blocked?: false
        default: true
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
    /// Fills the copy with `types`, in both tiers, and returns the instance it was filled from.
    typealias Hydrator = @Sendable (_ copy: WorkingCopy, _ types: [String]) async throws -> String?
    /// Sends what the copy's queue holds. Nil when the drain failed.
    typealias Drainer = @Sendable (_ copy: WorkingCopy) async -> DrainReport?
    /// Sends again the writes held for `reason`, and returns how many it released.
    typealias Releaser = @Sendable (_ copy: WorkingCopy, _ reason: BlockedReason) async throws -> UInt64
    /// Reads one item from the copy.
    typealias Reader = @Sendable (_ copy: WorkingCopy, _ id: String) async throws -> Item?

    /// What a closed store holds that the server hasn't taken, and the removal that loses exactly that.
    struct Unsent: Sendable {
        /// The pads the writes change.
        let pads: Int
        let writes: Int
        let remove: @Sendable () async throws -> Void
    }

    /// What setting a damaged store aside kept.
    struct SetAsideOutcome: Sendable, Equatable {
        /// Whether the new store holds every unsent write of the damaged one.
        var keptEverything: Bool
        /// Writes held because the damaged store didn't say which instance it was built from.
        var held: Int
        /// Writes held because a record that decides how each is sent couldn't be read. Only a person releases these.
        var recordUnread: Int
    }

    /// The store's unsent writes, its removal and setting it aside, which tests can follow.
    struct StoreFiles: Sendable {
        var unsent: @Sendable (URL) async throws -> Unsent
        /// Sets a damaged store aside and makes a new one with the writes it could read.
        var setAside: @Sendable (URL) async throws -> SetAsideOutcome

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
            setAside: { store in
                let setAside = try await WorkingCopy.setAsideDamaged(store: store)
                return SetAsideOutcome(keptEverything: setAside.whole && setAside.unread == 0, held: Int(setAside.held),
                                recordUnread: Int(setAside.recordUnread))
            })
    }

    let settings: PadMarfaSettings
    let signIns: any PadSignIns
    let store: URL
    private(set) var copy: WorkingCopy?
    private(set) var problem: PadMarfaProblem? {
        didSet { if let problem, problem != oldValue { onProblem?(problem) } }
    }
    /// Whether a sign-in is kept for the server in Settings.
    private(set) var isSignedIn = false
    /// Whether a hydration finished since the copy opened. Until then the copy may not know the pads' type yet.
    private(set) var hasHydrated = false

    /// Called with every change the copy tells, after the library handled it.
    @ObservationIgnored var onChange: (@MainActor (Change) -> Void)?
    /// Called with the server's answers to queued writes, from the copy's changes and from each drain's report, so
    /// an answer heard twice reaches it twice. Returns the writes the copy can forget.
    @ObservationIgnored var onAnswers: (@MainActor ([PadMarfaAnswer]) -> [String])?
    /// Called once each time a new problem appears.
    @ObservationIgnored var onProblem: (@MainActor (PadMarfaProblem) -> Void)?
    /// Called when the copy opens, so a pad can send what waited for it.
    @ObservationIgnored var onOpen: (@MainActor () -> Void)?
    /// Called when a hydration finishes, so a pad can send what the copy couldn't take before it knew the type.
    @ObservationIgnored var onHydrate: (@MainActor () -> Void)?
    /// Called when pads stop being kept in Marfa, after a sign-out removed the copy or when the destination turns
    /// Off, so the open pad becomes a local draft.
    @ObservationIgnored var onLocalDraft: (@MainActor () -> Void)?

    @ObservationIgnored private let opener: Opener
    @ObservationIgnored private let hydrator: Hydrator
    @ObservationIgnored private let drainer: Drainer
    @ObservationIgnored private let releaser: Releaser
    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private let retryDelay: @Sendable (_ failures: Int) -> Duration
    @ObservationIgnored private let files: StoreFiles
    @ObservationIgnored private var opening: Task<WorkingCopy?, Never>?
    /// Sends the writes a store kept while the destination is Off, then closes it.
    @ObservationIgnored private var draining: Task<Void, Never>?
    /// Sends what the open copy's queue holds. One drain runs at a time; a request during it drains once more after.
    @ObservationIgnored private var drainTask: Task<Void, Never>?
    @ObservationIgnored private var drainsAgain = false
    /// Follows a change of destination, after the change before it.
    @ObservationIgnored private(set) var switching: Task<Void, Never>?
    /// A store just set aside holds no copy, so it sends what it carried only once hydrated.
    @ObservationIgnored private var drainsAfterHydrating = false
    /// What the set-aside of the open copy's store kept, until a hydration says which instance it holds.
    @ObservationIgnored private var setAside: SetAsideOutcome?
    @ObservationIgnored private var following: [Task<Void, Never>] = []
    @ObservationIgnored private var hydrating: Task<Void, Never>?
    /// Hydrates again after a failure, waiting longer after each one.
    @ObservationIgnored private var hydrationRetry: Task<Void, Never>?
    @ObservationIgnored private var hydrationFailures = 0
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
         hydrator: @escaping Hydrator = { copy, types in
             _ = try await copy.hydrate(types: types, tier: .all)
             return try? await copy.status().instanceId
         },
         drainer: @escaping Drainer = { try? await $0.queue.drain() },
         releaser: @escaping Releaser = { try await $0.queue.release(reason: $1) },
         reader: @escaping Reader = { try await $0.items.get($1) },
         retryDelay: @escaping @Sendable (_ failures: Int) -> Duration = { .seconds(min(300, 5 << min($0, 6))) }) {
        self.settings = settings
        self.signIns = signIns
        self.store = store
        self.files = files
        self.opener = opener
        self.hydrator = hydrator
        self.drainer = drainer
        self.releaser = releaser
        self.reader = reader
        self.retryDelay = retryDelay
        settings.onDestinationChange = { [weak self] previous in self?.destinationChanged(from: previous) }
    }

    /// Opens and follows the copy if a sign-in is kept for the server in Settings and a destination is chosen. While
    /// the destination is Off, it opens a store only to send the writes it kept, then closes it. Reads the keychain,
    /// so the app calls it once at launch, and again after a sign-in.
    func start() {
        guard copy == nil, opening == nil, draining == nil, let address = settings.serverURL else { return }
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
        if settings.destination == .off {
            drainKeptWrites(with: server, generation: generation)
        } else {
            open(with: server, generation: generation)
        }
    }

    private func open(with server: Server, generation: Int) {
        let store = store
        let opener = opener
        let files = files
        opening = Task { [weak self] in
            do {
                var setAside: SetAsideOutcome?
                let copy: WorkingCopy
                do {
                    copy = try await opener(store, server)
                } catch MarfaError.storeDamaged {
                    guard self?.generation == generation else { return nil }
                    setAside = try await files.setAside(store)
                    copy = try await opener(store, server)
                }
                guard let self, self.generation == generation else {
                    await copy.close()
                    return nil
                }
                self.didOpen(copy, setAside: setAside)
                return copy
            } catch {
                guard let self, self.generation == generation else { return nil }
                self.opening = nil
                self.problem = PadMarfaProblem(error) ?? .unavailable
                return nil
            }
        }
    }

    /// Opens the store only when it holds writes the server hasn't taken, sends them, and closes it: no hydration
    /// and no following. A closed copy tells no changes, so the drain's report carries the answers, and the copy forgets
    /// those the pad has handled before it closes. Closing the library cancels the drain; what it didn't send stays.
    private func drainKeptWrites(with server: Server, generation: Int) {
        let store = store
        let opener = opener
        let drainer = drainer
        let files = files
        draining = Task { [weak self] in
            defer { if self?.generation == generation { self?.draining = nil } }
            guard let unsent = try? await files.unsent(store), unsent.writes > 0, self?.generation == generation,
                  let copy = try? await opener(store, server) else { return }
            if self?.generation == generation, let report = await drainer(copy), !Task.isCancelled,
               let forget = self?.answered(report.verdicts), !forget.isEmpty {
                _ = try? await copy.queue.forgetAnswered(ids: forget)
            }
            await copy.close()
        }
    }

    /// Turning Marfa on starts the library; turning it off stops following and sends only what the store kept.
    private func destinationChanged(from previous: PadMarfaDestination) {
        guard (previous == .off) != (settings.destination == .off) else { return }
        if settings.destination == .off { onLocalDraft?() }
        let earlier = switching
        switching = Task { [weak self] in
            await earlier?.value
            await self?.restart()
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

    /// `setAside` is set when the copy opened on a store made by setting a damaged one aside.
    private func didOpen(_ copy: WorkingCopy, setAside: SetAsideOutcome?) {
        self.copy = copy
        let changes = copy.changes()
        let updates = copy.updates()
        following = [
            Task { [weak self] in
                for await change in changes {
                    guard let self else { return }
                    self.handle(change, from: copy)
                }
            },
            Task { [weak self] in
                for await update in updates {
                    guard let self else { return }
                    self.handle(update)
                }
            },
        ]
        if let setAside {
            self.setAside = setAside
            drainsAfterHydrating = true
            problem = .copySetAside(keptEverything: setAside.keptEverything,
                                    waiting: setAside.held + setAside.recordUnread)
        }
        hydrate()
        drainSoon()
        onOpen?()
    }

    private func handle(_ change: Change, from copy: WorkingCopy) {
        switch change.origin {
        case .answered(let answer):
            forget(answered([PadMarfaAnswer(answer)]), in: copy)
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

    /// Hydrates the copy, unless a hydration is running. A failed one is tried again, further apart each time, until
    /// one succeeds: a copy never hydrated tries nothing itself after a failure that won't mend by waiting, and a
    /// store just set aside sends nothing until it is hydrated.
    private func hydrate() {
        guard hydrating == nil, let copy else { return }
        hydrationRetry?.cancel()
        hydrationRetry = nil
        let types = heldTypes
        let hydrator = hydrator
        let generation = generation
        hydrating = Task { [weak self] in
            do {
                let instance = try await hydrator(copy, types)
                guard let self, self.generation == generation else { return }
                self.hydrating = nil
                await self.hydrated(copy, from: instance)
            } catch {
                guard let self, self.generation == generation else { return }
                self.hydrating = nil
                let found = PadMarfaProblem(error)
                if let found { self.problem = found }
                // A refused sign-in waits for the person to sign in again.
                if found != .signedOut { self.retryHydration(generation: generation) }
            }
        }
    }

    private func retryHydration(generation: Int) {
        let delay = retryDelay(hydrationFailures)
        hydrationFailures += 1
        hydrationRetry = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.generation == generation else { return }
            self.hydrationRetry = nil
            self.hydrate()
        }
    }

    /// Releases what a set-aside held for want of an instance when PadPad knows the copy holds the same one, then
    /// sends what the queue holds and lets the pad send what waited for the type.
    private func hydrated(_ copy: WorkingCopy, from instance: String?) async {
        hasHydrated = true
        hydrationFailures = 0
        let recorded = settings.lastInstance
        if let instance {
            if let recorded, recorded != instance { settings.instanceChanged = true }
            settings.lastInstance = instance
        }
        if let kept = setAside {
            setAside = nil
            // The damaged store didn't say its instance, but PadPad recorded the one this store was built from. Only
            // when that is the instance now, and the store never held writes for another, do they go to the server
            // they were made for. Writes held for an unread record wait for a person.
            var held = kept.held
            if held > 0, let instance, instance == recorded, !settings.instanceChanged,
               let released = try? await releaser(copy, .instanceChanged) {
                held = max(0, held - Int(released))
            }
            // Said again, since a failed hydration may have replaced the message.
            if self.copy === copy {
                problem = .copySetAside(keptEverything: kept.keptEverything, waiting: held + kept.recordUnread)
            }
        }
        guard self.copy === copy else { return }
        drainsAfterHydrating = false
        drainSoon()
        onHydrate?()
    }

    /// Asks the copy to send what its queue holds, without waiting, and hands the drain's answers to the pad. The copy
    /// drains again by itself when the server answers after it couldn't.
    func drainSoon() {
        guard let copy, !drainsAfterHydrating else { return }
        guard drainTask == nil else {
            drainsAgain = true
            return
        }
        let drainer = drainer
        let generation = generation
        drainTask = Task { [weak self] in
            repeat {
                self?.drainsAgain = false
                let report = await drainer(copy)
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                if let report { self.forget(self.answered(report.verdicts), in: copy) }
            } while self?.drainsAgain == true
            self?.drainTask = nil
        }
    }

    /// Hands answers to the pad and returns the writes the copy can forget.
    private func answered(_ verdicts: [DrainVerdict]) -> [String] {
        answered(verdicts.map(PadMarfaAnswer.init))
    }

    private func answered(_ answers: [PadMarfaAnswer]) -> [String] {
        guard !answers.isEmpty else { return [] }
        return onAnswers?(answers) ?? []
    }

    /// Clears answered writes the pad has handled, so the store doesn't grow with every edit.
    func forget(_ ids: [String], in copy: WorkingCopy) {
        guard !ids.isEmpty else { return }
        Task { _ = try? await copy.queue.forgetAnswered(ids: ids) }
    }

    /// The item as the copy holds it.
    func item(_ id: String, in copy: WorkingCopy) async throws -> Item? {
        try await reader(copy, id)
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
        settings.forgetInstance()
        problem = nil
        onLocalDraft?()
        return .signedOut
    }

    /// Signs out for Reset App, then restores every Marfa setting.
    func reset(confirming confirm: @MainActor (_ pads: Int) async -> Bool) async -> SignOutResult {
        let result = await signOut(confirming: confirm)
        if result == .signedOut { settings.reset() }
        return result
    }

    /// Closes the copy without waiting on the network: a drain running is canceled, and what it didn't send stays in
    /// the store.
    private func closeCopy() async {
        generation += 1
        let copy = await opening?.value ?? copy
        opening = nil
        draining?.cancel()
        await draining?.value
        draining = nil
        drainTask?.cancel()
        await drainTask?.value
        drainTask = nil
        drainsAgain = false
        for task in following { task.cancel() }
        following = []
        hydrating?.cancel()
        hydrating = nil
        hydrationRetry?.cancel()
        hydrationRetry = nil
        hydrationFailures = 0
        drainsAfterHydrating = false
        setAside = nil
        self.copy = nil
        hasHydrated = false
        await copy?.close()
    }
}
