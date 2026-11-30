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
    /// some unsent writes couldn't be read; they stay in the copy set aside.
    case copySetAside(keptEverything: Bool)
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
        case .copySetAside(let keptEverything):
            PadMessage(text: "PadPad replaced a damaged copy of Marfa.",
                       hint: keptEverything ? "Your unsent changes were kept."
                           : "Some unsent changes couldn’t be read. The damaged copy is still on this Mac.")
        case .typeNotAllowed: PadMessage(text: "PadPad can’t keep pads as this type.", hint: "Choose another type in Settings.")
        case .refused: PadMessage(text: "Marfa didn’t accept this pad’s last change.", hint: "Your text is still here.")
        case .unavailable: PadMessage(text: "PadPad can’t reach Marfa right now.", hint: "Your pads are kept on this Mac.")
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

/// Why Marfa didn't take one of PadPad's writes, for an answer that won't change by itself. A blocked write the
/// person can mend by signing in again is not one, and neither is a write held for another instance until PadPad
/// knows the copy holds a different one.
enum PadMarfaFailure: Equatable, Sendable {
    case refused(needsUpdate: Bool)
    case dead
    /// The write conflicted and the server kept no copy of it.
    case conflict
    case held(BlockedReason)

    init?(_ verdict: Verdict?, instanceDiffers: Bool) {
        switch verdict {
        case .refused(let refusal)?: self = .refused(needsUpdate: refusal.code == "contract_mismatch")
        case .dead?: self = .dead
        case .conflicted(nil, _, _)?: self = .conflict
        case .blocked(.credentialRefused, _)?: return nil
        case .blocked(.instanceChanged, _)? where !instanceDiffers: return nil
        case .blocked(let reason, _)?: self = .held(reason)
        default: return nil
        }
    }

    /// Why, in a sentence that follows "Marfa didn't take this draft."
    var reason: String {
        switch self {
        case .refused(true): "PadPad needs an update to work with this Marfa."
        case .refused(false): "Marfa refused it."
        case .dead: "PadPad couldn’t send it."
        case .conflict, .held(.conflictUnresolved): "It conflicted with a change made elsewhere."
        case .held(.failingAlone): "Marfa kept failing to take it."
        case .held(.keySpent): "It couldn’t be sent again safely."
        case .held(.ancestorUnavailable): "The version it changed is no longer in Marfa."
        case .held(.serverRestored): "Marfa was restored to an earlier point."
        case .held(.recordUnread): "Part of PadPad’s copy of Marfa couldn’t be read."
        case .held(.instanceChanged): "It was made for a different Marfa."
        case .held(.credentialRefused): "PadPad is signed out of Marfa."
        }
    }

    /// What the pad that still shows the text says.
    var padMessage: PadMessage {
        self == .refused(needsUpdate: true) ? PadMarfaProblem.needsUpdate.message : PadMarfaProblem.refused.message
    }
}

/// The text of writes Marfa didn't take, for one item, read from the queue so it can be shown again.
struct PadMarfaRecovery: Equatable, Sendable {
    /// The first of `writes` in queue order, which names this text wherever it is shown.
    let id: String
    /// Every write of PadPad's to the item that won't reach Marfa: the failed ones and those waiting on them.
    let writes: Set<String>
    let itemID: String?
    /// Whether the item's create failed, so no item holds any of the text.
    let createFailed: Bool
    let failure: PadMarfaFailure
    /// The title and text the writes carried, else the item's as the copy holds it.
    let title: String?
    let body: String?
}

/// Why writes Marfa didn't take may leave the queue: where their text is now, or that the person let it go.
enum PadMarfaRelease: CaseIterable {
    /// A recovered draft's file on disk holds their text.
    case keptOnDisk
    /// The person saved their text as a file.
    case savedAsFile
    /// A newer write in the queue carries all of their text, or they carried none.
    case sentAgain
    /// The person discarded their text where PadPad showed it.
    case discarded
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
    /// Sends again a blocked write. False when the queue didn't release it.
    typealias Releaser = @Sendable (_ copy: WorkingCopy, _ id: String) async throws -> Bool
    /// Reads one item from the copy.
    typealias Reader = @Sendable (_ copy: WorkingCopy, _ id: String) async throws -> Item?
    /// Closes the copy. Tests keep the fake open, so it can be opened again.
    typealias Closer = @Sendable (_ copy: WorkingCopy) async -> Void

    /// What a closed store holds that the server hasn't taken, and the removal that loses exactly that.
    struct Unsent: Sendable {
        /// The pads the writes change.
        let pads: Int
        /// How many writes `losing` counts.
        let writes: Int
        let remove: @Sendable () async throws -> Void

        /// The writes whose loss matters if the store is removed: every write whose text PadPad hasn't shown elsewhere,
        /// and every shown write still unanswered, which may yet change its item. A closed store doesn't say what a
        /// write depends on, so a shown write counts even behind a write that never goes. A shown write Marfa answered
        /// without taking never goes again by itself, so it costs nothing; a closed store gives a verdict without its
        /// reason, so that includes one blocked only until a sign-in.
        static func losing(_ writes: [UnsentWrite], settled: Set<String>) -> [UnsentWrite] {
            writes.filter { !settled.contains($0.id) || $0.verdict == nil }
        }

        /// The pads `writes` change.
        static func pads(_ writes: [UnsentWrite]) -> Int {
            Set(writes.map { $0.itemId ?? $0.id }).count
        }
    }

    /// The store's unsent writes, its removal and setting it aside, which tests can follow.
    struct StoreFiles: Sendable {
        /// Reads the store's unsent writes, given the writes whose text PadPad showed elsewhere.
        var unsent: @Sendable (URL, _ settled: Set<String>) async throws -> Unsent
        /// Sets a damaged store aside and makes a new one with the writes it could read. True when the new store holds
        /// every unsent write of the damaged one.
        var setAside: @Sendable (URL) async throws -> Bool

        static let system = StoreFiles(
            unsent: { store, settled in
                let unsent = try await WorkingCopy.unsentWrites(in: store)
                let losing = Unsent.losing(unsent.writes, settled: settled)
                return Unsent(pads: Unsent.pads(losing), writes: losing.count,
                              remove: {
                                  guard FileManager.default.fileExists(atPath: store.path) else { return }
                                  try await WorkingCopy.remove(store: store, confirming: unsent)
                              })
            },
            setAside: { store in
                let setAside = try await WorkingCopy.setAsideDamaged(store: store)
                return setAside.whole && setAside.unread == 0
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
    /// Off, so the open pad becomes a local draft. True when the copy stays, so the pad can go on in its item when
    /// Marfa turns on again.
    @ObservationIgnored var onLocalDraft: (@MainActor (_ keepsCopy: Bool) -> Void)?
    /// Called once for each item whose writes Marfa didn't take, with their text. Returns why the writes may leave the
    /// queue once the text is shown somewhere, so the library settles them; nil leaves them for the next look.
    @ObservationIgnored var onFailure: (@MainActor (PadMarfaRecovery) -> PadMarfaRelease?)?
    /// The writes whose text a window shows that no file on disk holds, such as a recovered draft whose file couldn't
    /// be written. `settle(_:because:)` never lets them go.
    @ObservationIgnored var textOnlyInMemory: (@MainActor () -> Set<String>)?

    @ObservationIgnored private let opener: Opener
    @ObservationIgnored private let hydrator: Hydrator
    @ObservationIgnored private let drainer: Drainer
    @ObservationIgnored private let releaser: Releaser
    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private let closer: Closer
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
    /// Whether the set-aside that made the open copy's store kept every unsent write. Nil when it wasn't set aside.
    @ObservationIgnored private var setAside: Bool?
    /// Whether the open copy holds the instance PadPad recorded, once a hydration says which it holds.
    @ObservationIgnored private var instance: InstanceMatch = .unknown
    /// Looks through the queue for writes Marfa didn't take. One look runs at a time; a request during it looks once
    /// more after.
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var recoversAgain = false

    private enum InstanceMatch { case unknown, matches, differs }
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
         releaser: @escaping Releaser = { try await $0.queue.release($1) },
         reader: @escaping Reader = { try await $0.items.get($1) },
         closer: @escaping Closer = { await $0.close() },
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
        self.closer = closer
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
        let closer = closer
        let files = files
        opening = Task { [weak self] in
            do {
                var setAside: Bool?
                let copy: WorkingCopy
                do {
                    copy = try await opener(store, server)
                } catch MarfaError.storeDamaged {
                    guard self?.generation == generation else { return nil }
                    setAside = try await files.setAside(store)
                    copy = try await opener(store, server)
                }
                guard let self, self.generation == generation else {
                    await closer(copy)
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
        let closer = closer
        let files = files
        let settled = settings.settledWrites
        draining = Task { [weak self] in
            defer { if self?.generation == generation { self?.draining = nil } }
            guard let unsent = try? await files.unsent(store, settled), unsent.writes > 0, self?.generation == generation,
                  let copy = try? await opener(store, server) else { return }
            if self?.generation == generation, let report = await drainer(copy), !Task.isCancelled,
               let forget = self?.answered(report.verdicts), !forget.isEmpty {
                _ = try? await copy.queue.forgetAnswered(ids: forget)
            }
            // What Marfa didn't take is shown again before the store closes, since nothing reads it while Off.
            for _ in 0..<3 {
                guard let self, self.generation == generation, !Task.isCancelled else { break }
                self.recoversAgain = false
                await self.recover(in: copy)
                if !self.recoversAgain { break }
            }
            await closer(copy)
        }
    }

    /// Waits until the writes a store kept while Off have been sent and the store closed.
    func keptWritesDrained() async {
        await draining?.value
    }

    /// Turning Marfa on starts the library; turning it off stops following and sends only what the store kept.
    private func destinationChanged(from previous: PadMarfaDestination) {
        guard (previous == .off) != (settings.destination == .off) else { return }
        if settings.destination == .off { onLocalDraft?(true) }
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
    private func didOpen(_ copy: WorkingCopy, setAside: Bool?) {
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
            problem = .copySetAside(keptEverything: setAside)
        }
        hydrate()
        drainSoon()
        onOpen?()
        recoverSoon()
    }

    private func handle(_ change: Change, from copy: WorkingCopy) {
        switch change.origin {
        case .answered(let answer):
            forget(answered([PadMarfaAnswer(answer)]), in: copy)
        case .stopped(let error), .queueNotDrained(let error):
            if let found = PadMarfaProblem(error) { problem = found }
        case .serverReachable, .queueDrained:
            serverAnswered()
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
        case .following: serverAnswered()
        default: break
        }
    }

    /// The server answers again, so a problem it caused is over. A replaced copy stays said while it is open.
    private func serverAnswered() {
        guard problem != .storeDamaged else { return }
        problem = setAside.map { .copySetAside(keptEverything: $0) }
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

    /// Records the instance the copy was filled from. Writes held for another instance go to the server once PadPad
    /// knows the copy holds the instance it recorded before, and the store never held another; otherwise they are
    /// shown again, and that decision stands: none is sent later. Then sends what the queue holds and lets the pad
    /// send what waited for the type.
    private func hydrated(_ copy: WorkingCopy, from instance: String?) async {
        hasHydrated = true
        hydrationFailures = 0
        if let instance {
            let recorded = settings.lastInstance
            self.instance = recorded == instance && !settings.instanceChanged ? .matches : .differs
            if let recorded, recorded != instance { settings.instanceChanged = true }
            settings.lastInstance = instance
        }
        if self.instance == .matches, let writes = try? await copy.queue.all() {
            let settled = settings.settledWrites
            for write in writes where !settled.contains(write.id) {
                guard case .blocked(.instanceChanged, _)? = write.verdict else { continue }
                _ = try? await releaser(copy, write.id)
            }
        }
        guard self.copy === copy else { return }
        // Said again, since a failed hydration may have replaced the message.
        if let setAside { problem = .copySetAside(keptEverything: setAside) }
        drainsAfterHydrating = false
        drainSoon()
        onHydrate?()
        recoverSoon()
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

    /// A failure is never forgotten here: the look through the queue shows its text again first.
    private func answered(_ answers: [PadMarfaAnswer]) -> [String] {
        guard !answers.isEmpty else { return [] }
        let failed = Set(answers.filter { failure(of: $0.verdict) != nil }.map(\.id))
        let forget = (onAnswers?(answers) ?? []).filter { !failed.contains($0) }
        if !failed.isEmpty { recoverSoon() }
        return forget
    }

    /// Why Marfa didn't take a write with this answer, or nil when it took it or may still.
    func failure(of verdict: Verdict?) -> PadMarfaFailure? {
        let failure = PadMarfaFailure(verdict, instanceDiffers: instance == .differs)
        // Its text is about to be shown as not taken, so no later hydration may send it, or any write held like it.
        if failure == .held(.instanceChanged), !settings.instanceChanged { settings.instanceChanged = true }
        return failure
    }

    /// The one way a write Marfa didn't take leaves the queue, the look through the queue included: its text is safe
    /// elsewhere, as `reason` says at each call, so it goes once Marfa stops trying it, and is never shown again. Kept
    /// across launches. A write whose text a window shows only in memory stays, whatever the reason, until that text is
    /// on disk or the person decides in that window.
    func settle(_ writes: Set<String>, because reason: PadMarfaRelease) {
        if !admit(writes) { return }
        recoverSoon()
    }

    /// Adds to the settled writes those whose text isn't shown only in memory. False when it added none.
    private func admit(_ writes: Set<String>) -> Bool {
        let settling = writes.subtracting(textOnlyInMemory?() ?? [])
        guard !settling.isEmpty else { return false }
        settings.settledWrites.formUnion(settling)
        return true
    }

    /// The settled writes in `writes` that never go to the server: one Marfa answered without taking that stays in the
    /// queue because no call takes it out without sending it again, such as one sent with a spent key, and an
    /// unanswered one that waits on it. A write blocked only until a sign-in goes again, so it isn't one.
    func stuck(_ writes: [QueuedWrite]) -> Set<String> {
        let settled = settings.settledWrites
        var stuck = Set<String>()
        var unanswered = Set<String>()
        for write in writes {
            if write.verdict == nil { unanswered.insert(write.id) }
            guard settled.contains(write.id) else { continue }
            switch write.verdict {
            case .blocked(.credentialRefused, _)?:
                continue
            case .blocked?:
                stuck.insert(write.id)
            case nil:
                let behind = write.follows.map { stuck.contains($0) && unanswered.contains($0) } ?? false
                if behind || !stuck.isDisjoint(with: write.dependsOn) { stuck.insert(write.id) }
            default:
                continue
            }
        }
        return stuck
    }

    /// Looks through the open copy's queue for writes Marfa didn't take, without waiting.
    func recoverSoon() {
        guard onFailure != nil, let copy else { return }
        guard recoveryTask == nil else {
            recoversAgain = true
            return
        }
        let generation = generation
        recoveryTask = Task { [weak self] in
            repeat {
                guard let self, self.generation == generation else { return }
                self.recoversAgain = false
                await self.recover(in: copy)
            } while self?.recoversAgain == true
            if self?.generation == generation { self?.recoveryTask = nil }
        }
    }

    /// Waits until no look through the queue is running.
    func recoveriesFinished() async {
        while let task = recoveryTask {
            await task.value
            if recoveryTask == task { return }
        }
    }

    /// Shows again, once per item, the text of writes Marfa didn't take, then takes out of the queue every write whose
    /// text is shown elsewhere: a refused one is discarded, a blocked or dead one withdrawn, and an answered one
    /// forgotten. A write still unanswered, and one only a person can release, stays until a later look.
    private func recover(in copy: WorkingCopy) async {
        guard onFailure != nil else { return }
        let known = settings.settledWrites
        guard let writes = try? await copy.queue.all() else { return }
        let gone = known.subtracting(writes.map(\.id))
        if !gone.isEmpty { settings.settledWrites.subtract(gone) }
        var keys: [String] = []
        var groups: [String: [QueuedWrite]] = [:]
        var grouped = Set<String>()
        for write in writes where !known.contains(write.id) {
            // A write waiting on a failed one is refused with it, so it is shown and taken with it.
            let joins = failure(of: write.verdict) != nil
                || (write.verdict == nil && !grouped.isDisjoint(with: write.dependsOn))
            guard joins else { continue }
            let key = write.itemId ?? write.id
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(write)
            grouped.insert(write.id)
        }
        for key in keys {
            guard let group = groups[key], let recovery = await recovery(of: group, in: copy) else { continue }
            guard let onFailure, settings.settledWrites.isDisjoint(with: recovery.writes) else { continue }
            if let reason = onFailure(recovery) { settle(recovery.writes, because: reason) }
        }
        let settled = settings.settledWrites
        var forget: [String] = []
        // Latest first, so a write goes before the one it depends on.
        for write in writes.reversed() where settled.contains(write.id) {
            switch write.verdict {
            case .refused?:
                _ = try? await copy.queue.discard(write.id)
            case nil, .blocked(.keySpent, _)?, .blocked(.credentialRefused, _)?:
                break
            case .blocked?, .dead?:
                if let taken = try? await copy.queue.withdraw(write.id), !taken.isEmpty { recoversAgain = true }
            default:
                forget.append(write.id)
            }
        }
        if !forget.isEmpty { _ = try? await copy.queue.forgetAnswered(ids: forget) }
    }

    /// The title and text an item's failed writes carried, in queue order, and the item's own for what they didn't.
    private func recovery(of group: [QueuedWrite], in copy: WorkingCopy) async -> PadMarfaRecovery? {
        guard let failure = group.lazy.compactMap({ self.failure(of: $0.verdict) }).first else { return nil }
        var type: String?
        // A cleared property holds nil.
        var properties: [String: String?] = [:]
        for write in group {
            if write.kind == .createItem, let created = write.body["type"]?.string { type = created }
            for name in write.body["clear_properties"]?.array ?? [] {
                if let name = name.string { properties[name] = .some(nil) }
            }
            for member in write.body["properties"]?.object?.members ?? [] {
                properties[member.key] = .some(member.value.string)
            }
        }
        let itemID = group.first?.itemId
        var row: Item?
        if let itemID { row = try? await copy.items.get(itemID) }
        let itemType = try? await copy.catalog.itemType(type ?? row?.type ?? settings.type)
        let titleField = itemType?.titleField ?? "title"
        let bodyField = itemType?.bodyField ?? "body"
        guard let first = group.first else { return nil }
        return PadMarfaRecovery(
            id: first.id, writes: Set(group.map(\.id)), itemID: itemID,
            createFailed: group.contains { $0.kind == .createItem && self.failure(of: $0.verdict) != nil },
            failure: failure,
            title: properties[titleField].map { $0 ?? "" } ?? row?.title,
            body: properties[bodyField].map { $0 ?? "" } ?? row?.body)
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
            unsent = try await files.unsent(store, settings.settledWrites)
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
        onLocalDraft?(false)
        settings.forgetCopy()
        problem = nil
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
        recoveryTask?.cancel()
        await recoveryTask?.value
        recoveryTask = nil
        recoversAgain = false
        for task in following { task.cancel() }
        following = []
        hydrating?.cancel()
        hydrating = nil
        hydrationRetry?.cancel()
        hydrationRetry = nil
        hydrationFailures = 0
        drainsAfterHydrating = false
        setAside = nil
        instance = .unknown
        self.copy = nil
        hasHydrated = false
        if let copy { await closer(copy) }
    }
}
