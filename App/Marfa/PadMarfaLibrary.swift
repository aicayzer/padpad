import Foundation
import Marfa
import Observation
import OSLog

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
    /// The owner's approval of the last sign-in left out scopes PadPad asked for, such as writing the pads' type.
    case scopesLeftOut([String])
    /// The server refused a pad's last change. The pad keeps its text.
    case refused
    /// Anything else that stopped PadPad from using Marfa.
    case unavailable

    init?(_ error: any Error) {
        guard let error = error as? MarfaError else {
            self = .unavailable
            return
        }
        // The driver fills the copy again by itself.
        if error.isOffline || error.isTransient || error.isHydrationNeeded { return nil }
        switch error {
        case .contractMismatch: self = .needsUpdate
        case .serverTooOld: self = .serverTooOld
        case .storeDamaged, .wrongSchema, .unsentDiffers: self = .storeDamaged
        case .signedOut, .unauthorized: self = .signedOut
        case .unknownType, .forbidden: self = .typeNotAllowed
        // The copy or the server refused the values, such as a property of the wrong kind for the type.
        case .validation: self = .refused
        case .canceled, .closed, .keyChanging: return nil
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
        // PadPad counts as left out only what writing the notes' type needs, so the words never name a scope.
        case .scopesLeftOut:
            PadMessage(text: "Marfa didn’t allow PadPad to save your pads.",
                       hint: "Sign in again and allow it to keep your pads in Marfa.")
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

    /// Whether Marfa took the write: accepted, merged or conflicted. The copy forgets only these. A refused write that
    /// carries no text, such as a move to the Trash, is forgotten too, and its refusal would go untold.
    var wasTaken: Bool {
        switch verdict {
        case .accepted?, .merged?, .conflicted?: true
        case .refused?, .blocked?, .dead?, nil: false
        }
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
/// person can mend by signing in again is not one. A write held for another instance is one: Marfa holds it so only
/// when the copy was filled from an instance other than the one the write was made for.
enum PadMarfaFailure: Equatable, Sendable {
    /// The server refused the write. `message` is what the server said, shown to the person as it is.
    case refused(needsUpdate: Bool, message: String?)
    case dead
    /// The write conflicted and the server kept no copy of it.
    case conflict
    case held(BlockedReason)

    init?(_ verdict: Verdict?) {
        switch verdict {
        case .refused(let refusal)?:
            self = .refused(needsUpdate: refusal.code == "contract_mismatch", message: Self.serverMessage(refusal))
        case .dead?: self = .dead
        case .conflicted(nil, _, _)?: self = .conflict
        case .blocked(.credentialRefused, _)?: return nil
        case .blocked(let reason, _)?: self = .held(reason)
        default: return nil
        }
    }

    /// What the server said, with each property it wouldn't take, such as one the type doesn't declare. Nil when it
    /// gave no words.
    static func serverMessage(_ refusal: Refusal) -> String? {
        let fields = refusal.fields.map { "\($0.field): \($0.message)" }
        let parts = ([refusal.message ?? ""] + fields)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Why, in a sentence that follows "Marfa didn't take this draft."
    var reason: String {
        switch self {
        case .refused(true, _): "PadPad needs an update to work with this Marfa."
        case .refused(false, let message?): "Marfa refused it: \(message)"
        case .refused(false, nil): "Marfa refused it."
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

    /// What the pad that still shows the text says: the server's own words, where it gave a reason, such as a property
    /// the type doesn't declare.
    var padMessage: PadMessage {
        switch self {
        case .refused(true, _): PadMarfaProblem.needsUpdate.message
        case .refused(false, let message?): PadMessage(text: PadMarfaProblem.refused.message.text, hint: message)
        default: PadMarfaProblem.refused.message
        }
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
    /// A move to or from the Trash, which carries no text.
    case carriesNoText
}

/// The title and text an item holds as far as a pad's writes say. Nil for a field no write set.
struct PadMarfaFields {
    var title: String?
    var body: String?

    init(title: String? = nil, body: String? = nil) {
        self.title = title
        self.body = body
    }

    init(_ text: PadMarfaText) {
        self.init(title: text.title, body: text.body)
    }

    /// What a pad's write sets. An edit sets only what changed; a create sets every field, a missing one to empty.
    init(_ write: QueuedWrite, fields: (title: String, body: String)) {
        let properties = write.body["properties"]?.object
        let cleared = write.body["clear_properties"]?.array?.contains { $0.string == fields.title } == true
        title = cleared ? "" : properties?[fields.title]?.string
        body = properties?[fields.body]?.string
        if write.kind == .createItem {
            title = title ?? ""
            body = body ?? ""
        }
    }

    mutating func take(_ other: PadMarfaFields) {
        if let title = other.title { self.title = title }
        if let body = other.body { self.body = body }
    }

    func taking(_ other: PadMarfaFields) -> PadMarfaFields {
        var fields = self
        fields.take(other)
        return fields
    }
}

/// What a note window opens on, as `PadMarfaLibrary.open(note:sparing:)` reads it.
struct PadMarfaOpening {
    /// The note as the copy holds it.
    let row: Item
    let fields: (title: String, body: String)
    /// The writes PadPad queued for the note that the window holds as its own.
    let writes: [QueuedWrite]
    /// The fields that are safe as the row shows them: those neither one of `writes` nor a settled write that may still
    /// reach Marfa sets last.
    let rowFields: PadMarfaFields
    /// Whether a settled write that may still reach Marfa sets the text last, so the window shows it as unsaved.
    let bodyUnsent: Bool
}

/// What opening a note found, as `PadMarfaLibrary.open(note:sparing:)` reads it.
enum PadMarfaOpen {
    case note(PadMarfaOpening)
    /// A write to the note that Marfa didn't take, whose text was discarded or is kept elsewhere, stays in the queue
    /// until a look through it withdraws it, which needs the server.
    case withdrawing
    /// A write to the note that Marfa didn't take carries text that only a draft shows, or that a look through the
    /// queue is about to show in one.
    case changeNotTaken
}

/// A write a pad queues in the copy.
enum PadMarfaWrite: Sendable {
    case create(Draft)
    case update(String, Edit)
    /// An edit made on a version older than the one the copy holds, which the server merges.
    case updateAsRead(String, Edit)
    /// Moves a note to the Trash.
    case trash(String)
    /// Takes a note out of the Trash.
    case restore(String)
}

/// A note in the Trash, as the Trash sheet lists it.
struct PadTrashedNote: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    /// When it went to the Trash, where Marfa says.
    let trashedAt: Date?
}

/// Why the Trash can't be read or changed, in PadPad's words.
enum PadTrashProblem: LocalizedError, Equatable {
    /// No sign-in, or Marfa refused the one kept.
    case signedOut
    /// Only the server answers for the Trash, and it can't be reached.
    case offline
    case notRestored

    var errorDescription: String? {
        switch self {
        case .signedOut: "Sign in again to see the Trash."
        case .offline: "PadPad can’t reach the Trash right now. Try again when you’re online."
        case .notRestored: "PadPad couldn’t restore this note. Try again."
        }
    }
}

/// A move to or from the Trash that Marfa didn't take. It changed nothing and carries no text, so it is told once and
/// let go of.
struct PadTrashFailure: Equatable {
    /// True for a restore, false for a move to the Trash.
    let restoring: Bool
    /// The note's name, where PadPad knows it.
    let name: String?
    let failure: PadMarfaFailure
    /// The server's code, where it refused the move.
    var code: String? = nil

    /// The code a refusal carries: the envelope's, else the reason, which holds the server's code verbatim.
    static func code(of verdict: Verdict?) -> String? {
        guard case .refused(let refusal)? = verdict else { return nil }
        return refusal.code ?? refusal.reason
    }
}

/// PadPad's one working copy of a Marfa: opened with the sign-in's server and kept in step by the package's
/// `CopyDriver`, which hydrates it with the granted types, follows it, sends its queue, and releases a write blocked on a
/// spent key once. Writes land in the copy's queue at once and reach the server when it answers, so nothing waits on the
/// network to type, close, clear or quit. The library keeps what PadPad decides: which answered writes leave the queue,
/// and what Marfa didn't take.
@MainActor
@Observable
final class PadMarfaLibrary {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "PadPad", category: "marfa")
    /// Opens the working copy. Tests hand back `WorkingCopy.fake`.
    typealias Opener = @Sendable (_ store: URL, _ server: Server) async throws -> WorkingCopy
    /// Fills a copy that holds a fill already with `types`, in both tiers, when it holds others, and returns whether the
    /// copy is whole. A copy never filled, or one the server let go of, is the driver's to fill, so it returns false.
    typealias Filler = @Sendable (_ driver: CopyDriver, _ types: [String]) async throws -> Bool
    /// Sends what a store kept while Save to is This Mac holds. Nil when the drain failed.
    typealias Drainer = @Sendable (_ copy: WorkingCopy) async -> DrainReport?
    /// Reads one item from the copy.
    typealias Reader = @Sendable (_ copy: WorkingCopy, _ id: String) async throws -> Item?
    /// Closes the copy, through its driver when it has one. Tests keep the fake open, so it can be opened again.
    typealias Closer = @Sendable (_ copy: WorkingCopy, _ driver: CopyDriver?) async -> Void
    /// Runs once a driver is made, before the library uses it. Tests hold it, so they send by hand.
    typealias DriverStart = @Sendable (_ driver: CopyDriver) async -> Void
    /// Reads every write the copy's queue holds.
    typealias QueueReader = @Sendable (_ copy: WorkingCopy) async throws -> [QueuedWrite]
    /// Queues a pad's write in the copy.
    typealias Writer = @Sendable (_ copy: WorkingCopy, _ write: PadMarfaWrite) async throws -> QueuedWrite
    /// Reads one page of the server's Trash for a type. Only the server answers it.
    typealias BinReader = @Sendable (_ copy: WorkingCopy, _ type: String, _ cursor: String?) async throws -> BinPage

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

        /// `losing(_:settled:)` for the writes an open copy's queue holds.
        static func losing(_ writes: [QueuedWrite], settled: Set<String>) -> [QueuedWrite] {
            writes.filter { write in
                switch write.verdict {
                case .accepted?, .merged?, .conflicted?: false
                case nil: true
                default: !settled.contains(write.id)
                }
            }
        }

        /// The pads `writes` change.
        static func pads(_ writes: [UnsentWrite]) -> Int {
            Set(writes.map { $0.itemId ?? $0.id }).count
        }

        static func pads(_ writes: [QueuedWrite]) -> Int {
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
    /// Keeps the open copy in step. Nil while it is closed.
    @ObservationIgnored private(set) var driver: CopyDriver?
    private(set) var problem: PadMarfaProblem? {
        didSet { if let problem, problem != oldValue { onProblem?(problem) } }
    }
    /// Whether a sign-in is kept for the server in Settings.
    private(set) var isSignedIn = false
    /// The name the owner gave themselves, where the sign-in lets PadPad read it. Nil while signed out, before it is
    /// read, or when Marfa can't be reached.
    private(set) var accountName: String?
    /// What a sign-out could not prove, in words, until the next sign-in. Nil when the server's answers showed the
    /// sign-in ended.
    private(set) var signOutNotice: String?

    static let unconfirmedSignOutNotice =
        "Signed out of Marfa on this Mac. The server didn’t confirm it ended PadPad’s access, so check your Marfa’s settings."
    /// The newest notes, for History, read from the copy again after each change it tells. Empty while the copy is
    /// closed.
    private(set) var recentNotes: [Item] = []
    @ObservationIgnored private var notesRefresh: Task<Void, Never>?
    static let recentNotesLimit = 20
    /// The scopes PadPad needs that the owner's approval of the last sign-in on this launch left out. Empty after a
    /// sign-out, and after a relaunch, since a sign-in read from the keychain doesn't say.
    private(set) var scopesLeftOut: [String] = []
    /// Whether a hydration finished since the copy opened. Until then the copy may not know the pads' type yet.
    private(set) var hasHydrated = false
    /// The types Save as offers, read from the copy when it opens and after each hydration. Empty while it is closed.
    private(set) var noteTypeChoices: [ItemType] = []

    /// Called with every change the copy tells, after the library handled it.
    @ObservationIgnored var onChange: (@MainActor (Change) -> Void)?
    /// Called with the server's answers to queued writes, from the copy's changes and from each drain's report, so
    /// an answer heard twice reaches it twice. Returns the writes the copy can forget.
    @ObservationIgnored var onAnswers: (@MainActor ([PadMarfaAnswer]) -> [String])?
    /// Called once each time a new problem appears.
    @ObservationIgnored var onProblem: (@MainActor (PadMarfaProblem) -> Void)?
    /// Called once for each move to or from the Trash that Marfa didn't take.
    @ObservationIgnored var onTrashFailure: (@MainActor (PadTrashFailure) -> Void)?
    /// Called after a move to or from the Trash was queued or let go, so a pad that kept its text through a move can
    /// go on in its note once the note is back in the copy.
    @ObservationIgnored var onTrashChanged: (@MainActor () -> Void)?
    /// Called when the copy opens, so a pad can send what waited for it.
    @ObservationIgnored var onOpen: (@MainActor () -> Void)?
    /// Called when a hydration finishes, so a pad can send what the copy couldn't take before it knew the type.
    @ObservationIgnored var onHydrate: (@MainActor () -> Void)?
    /// Called when pads stop being kept in Marfa, after a sign-out removed the copy or when Save to turns to This
    /// Mac, so the open pad becomes a local draft. True when the copy stays, so the pad can go on in its item when
    /// Marfa turns on again. Turning Off waits for the task it returns, in which the pad queues its text before the
    /// copy closes.
    @ObservationIgnored var onLocalDraft: (@MainActor (_ keepsCopy: Bool) -> Task<Bool, Never>?)?
    /// Called once for each item whose writes Marfa didn't take, with their text. Returns why the writes may leave the
    /// queue once the text is shown somewhere, so the library settles them; nil leaves them for the next look.
    @ObservationIgnored var onFailure: (@MainActor (PadMarfaRecovery) -> PadMarfaRelease?)?
    /// The writes among `settling` that hold the only copy of text a window shows: a recovered draft's whose file
    /// couldn't be written, and the last unsettled writes that carry the quick pad's text when no other write carries it
    /// or took it and no draft on disk holds it. `settle(_:because:)` never lets them go.
    @ObservationIgnored var onlyCopies: (@MainActor (_ settling: Set<String>) -> Set<String>)?

    @ObservationIgnored private let opener: Opener
    @ObservationIgnored private let filler: Filler
    @ObservationIgnored private let drainer: Drainer
    @ObservationIgnored private let driverStart: DriverStart
    @ObservationIgnored private let beforeSettling: @Sendable () async -> Void
    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private let closer: Closer
    @ObservationIgnored private let queueReader: QueueReader
    @ObservationIgnored private let writer: Writer
    @ObservationIgnored private let binReader: BinReader
    /// The names of notes PadPad moved to or from the Trash, to tell a move Marfa didn't take.
    @ObservationIgnored private var trashNames: [String: String] = [:]
    @ObservationIgnored private let files: StoreFiles
    @ObservationIgnored private var opening: Task<WorkingCopy?, Never>?
    /// Sends the writes a store kept while Save to is This Mac, then closes it.
    @ObservationIgnored private var draining: Task<Void, Never>?
    /// Follows a change of Save to, after the change before it.
    @ObservationIgnored private(set) var switching: Task<Void, Never>?
    /// Whether the set-aside that made the open copy's store kept every unsent write. Nil when it wasn't set aside.
    @ObservationIgnored private var setAside: Bool?
    /// Looks through the queue for writes Marfa didn't take. One look runs at a time; a request during it looks once
    /// more after.
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var recoversAgain = false
    /// Writes on their way into the queue, and whether a look waits until none is.
    @ObservationIgnored private var writing = 0
    @ObservationIgnored private var recoversAfterWrite = false

    /// The pads' writes as the copy last told them, each with the place it was queued in. Answers and reads of the
    /// queue keep it up to date. A write the copy forgot stays while it is the latest Marfa took for some property of
    /// its item, or while a later conflict made a copy from that item.
    @ObservationIgnored private var mirror: [String: (write: QueuedWrite, order: Int)] = [:]
    /// Answers heard before the pad learned of the write, applied once it does.
    @ObservationIgnored private var early: [String: Verdict] = [:]
    /// Text the copy held for an item when a pad took it from there, as another device's change.
    @ObservationIgnored private var held: [String: (fields: PadMarfaFields, order: Int)] = [:]
    @ObservationIgnored private var order = 0
    /// The place given to the last write a pad took on that was queued before PadPad started, before every place
    /// `order` gives.
    @ObservationIgnored private var queuedBeforeLaunch = 0

    @ObservationIgnored private var following: [Task<Void, Never>] = []
    /// The fill the library asked for when the copy opened, and whether it failed, so it is asked for again once the
    /// copy follows.
    @ObservationIgnored private var filling: Task<Void, Never>?
    @ObservationIgnored private var fillFailed = false
    /// Whether the copy followed its server at the last update.
    @ObservationIgnored private var wasFollowing = false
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
         filler: @escaping Filler = { driver, types in
             let status = try await driver.copy.status()
             switch status.hydration {
             case .complete, .stale:
                 if status.sliceTier != .all || !Set(types).isSubset(of: status.sliceTypes) {
                     try await driver.hydrate(CopyHydration(types: types, tier: .all))
                 }
                 return true
             case .never, .inProgress, .expired:
                 return false
             }
         },
         drainer: @escaping Drainer = { try? await $0.queue.drain() },
         driverStart: @escaping DriverStart = { _ in },
         beforeSettling: @escaping @Sendable () async -> Void = {},
         reader: @escaping Reader = { try await $0.items.get($1) },
         closer: @escaping Closer = { copy, driver in
             if let driver { await driver.close() } else { await copy.close() }
         },
         queueReader: @escaping QueueReader = { try await $0.queue.all() },
         writer: @escaping Writer = { copy, write in
             switch write {
             case .create(let draft): try await copy.items.create(draft)
             case .update(let id, let edit): try await copy.items.update(id, edit)
             case .updateAsRead(let id, let edit): try await copy.items.updateAsRead(id, edit)
             case .trash(let id): try await copy.items.delete(id)
             case .restore(let id): try await copy.items.restore(id)
             }
         },
         binReader: @escaping BinReader = { copy, type, cursor in
             try await copy.items.bin(type: type, after: cursor, limit: 100)
         }) {
        self.settings = settings
        self.signIns = signIns
        self.store = store
        self.files = files
        self.opener = opener
        self.filler = filler
        self.drainer = drainer
        self.driverStart = driverStart
        self.beforeSettling = beforeSettling
        self.reader = reader
        self.closer = closer
        self.queueReader = queueReader
        self.writer = writer
        self.binReader = binReader
        settings.onSaveToChange = { [weak self] _ in self?.saveToChanged() }
    }

    /// Opens and follows the copy if a sign-in is kept for the server in Settings and Save to is Marfa. While Save to
    /// is This Mac, it opens a store only to send the writes it kept, then closes it. Reads the keychain, so the app
    /// calls it once at launch, and again after a sign-in.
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
        refreshAccountName()
        if !settings.isOn {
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
        let driverStart = driverStart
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
                    await closer(copy, nil)
                    return nil
                }
                let driver = self.makeDriver(for: copy)
                await driverStart(driver)
                guard self.generation == generation else {
                    await closer(copy, driver)
                    return nil
                }
                self.didOpen(copy, driver: driver, setAside: setAside)
                return copy
            } catch {
                guard let self, self.generation == generation else { return nil }
                self.opening = nil
                self.problem = PadMarfaProblem(error) ?? .unavailable
                return nil
            }
        }
    }

    /// Opens the store only when it holds writes the server hasn't taken, sends them, and closes it: no driver, so no
    /// hydration and no following. A closed copy tells no changes, so the drain's report carries the answers, and the
    /// copy forgets those the pad has handled before it closes. Closing the library cancels the drain; what it didn't
    /// send stays. A write blocked on a spent key waits for the driver, which releases it once Marfa is on again.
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
            await closer(copy, nil)
        }
    }

    /// Waits until the writes a store kept while Off have been sent and the store closed.
    func keptWritesDrained() async {
        await draining?.value
    }

    /// Choosing Marfa starts the library; choosing This Mac stops following and sends only what the store kept.
    private func saveToChanged() {
        let leaving = settings.isOn ? nil : onLocalDraft?(true)
        let earlier = switching
        switching = Task { [weak self] in
            await earlier?.value
            _ = await leaving?.value
            await self?.restart()
        }
    }

    /// Signs in to `address` through the browser, asking for `scopesToAsk(at:)`, then keeps the address, chooses Marfa
    /// in Save to, and opens the copy with the new sign-in. A sign-in already kept for the address that writes the type
    /// is used as it is. Throws a `PadSignInOutcome`.
    func signInWithBrowser(to address: URL) async throws {
        let kept = holdsUsableSignIn(at: address)
        var leftOut: [String] = []
        if !kept {
            do {
                leftOut = Self.needed(in: try await signIns.signInWithBrowser(to: address, scopes: scopesToAsk(at: address)),
                                      for: settings.type)
            } catch {
                throw PadSignInOutcome(error)
            }
        }
        try await finishSignIn(at: address, fresh: !kept, leftOut: leftOut)
    }

    /// Starts a sign-in to `address` that the person approves with a code on any device, asking for what the browser
    /// asks for. Its `finish` does what a browser sign-in does once it is approved. Both throw a `PadSignInOutcome`.
    /// Nil when a sign-in already kept for the address writes the type, which is used as it is, as the browser's is.
    func startCodeSignIn(to address: URL) async throws -> PadCodeSignIn? {
        if holdsUsableSignIn(at: address) {
            try await finishSignIn(at: address, fresh: false)
            return nil
        }
        let started: PadCodeSignIn
        do {
            started = try await signIns.startCodeSignIn(to: address, scopes: scopesToAsk(at: address))
        } catch {
            throw PadSignInOutcome(error)
        }
        let type = settings.type
        return PadCodeSignIn(code: started.code, address: started.address, completeAddress: started.completeAddress,
                             expiresAt: started.expiresAt, finish: { [weak self] in
                                 let leftOut: [String]
                                 do {
                                     leftOut = Self.needed(in: try await started.finish(), for: type)
                                 } catch {
                                     throw PadSignInOutcome(error)
                                 }
                                 try await self?.finishSignIn(at: address, fresh: true, leftOut: leftOut)
                                 return leftOut
                             })
    }

    /// Chooses Marfa in Save to when a sign-in that writes the notes' type is kept for the server in Settings.
    /// Returns false when the person must sign in first.
    func chooseMarfa() -> Bool {
        guard let address = settings.serverURL, holdsUsableSignIn(at: address) else { return false }
        settings.saveTo = .marfa
        return true
    }

    /// Whether Marfa answers at `address`, for the tick beside it while it is typed.
    func answers(at address: URL) async -> Bool {
        await signIns.answers(at: address)
    }

    /// Whether a sign-in is kept for `address` that can write the notes' type. A key's reach can't be read, so the
    /// environment's key counts for its server, and the server refuses what it doesn't allow.
    private func holdsUsableSignIn(at address: URL) -> Bool {
        guard (try? signIns.server(at: address)) != nil else { return false }
        if signIns.usesKey { return true }
        guard let scopes = try? signIns.scopes(at: address) else { return false }
        return !SystemPadSignIns.lacks(settings.type, in: scopes)
    }

    /// What a sign-in to `address` asks for: writing the notes' type, and what the sign-in it replaces writes, since
    /// pads, notes and queued writes may still be of a type chosen before.
    private func scopesToAsk(at address: URL) -> [String] {
        SystemPadSignIns.scopes(for: settings.type, keeping: (try? signIns.scopes(at: address)) ?? [])
    }

    /// The scopes among those an approval left out that PadPad needs. The package adds `offline_access` to every
    /// request, and PadPad writes without it.
    private nonisolated static func needed(in leftOut: [String], for type: String) -> [String] {
        leftOut.filter { !SystemPadSignIns.lacks(type, in: [$0]) }
    }

    /// After a sign-in: a sign-in that can't write the notes' type throws `scopesLeftOut` when its approval left out
    /// scopes PadPad needs, else `typeNotGranted`. It replaced the sign-in kept for the server, so on the server PadPad
    /// keeps notes on, the copy goes on with it, sending what it allows, and the pads say what Marfa didn't allow until a
    /// later sign-in or sign-out. While Save to is This Mac on that server, the sign-in stays as long as the store holds
    /// writes to send with it, and is ended once it holds none. For any other server nothing uses it, so it is ended.
    /// Otherwise the address is kept and Save
    /// to becomes Marfa, which opens the copy. A `fresh` sign-in always opens the copy again, so it uses the new
    /// credential.
    private func finishSignIn(at address: URL, fresh: Bool, leftOut: [String] = []) async throws {
        signOutNotice = nil
        let lacksType = (try? signIns.scopes(at: address)).map { SystemPadSignIns.lacks(settings.type, in: $0) } ?? false
        if !leftOut.isEmpty || lacksType {
            if settings.isOn, settings.serverURL == address {
                await restart(leftOut: leftOut.isEmpty ? ["\(settings.type):write"] : leftOut)
            } else if settings.serverURL == address {
                // Save to is This Mac on this server. The store may still hold writes only a sign-in can send, so the
                // sign-in stays while it does, and the next sign-in asks for what those writes need too.
                await closeCopy()
                if !(await storeHoldsUnsentWrites()) { _ = try? await signIns.signOut(of: address) }
                await restart()
            } else {
                _ = try? await signIns.signOut(of: address)
            }
            throw leftOut.isEmpty ? PadSignInOutcome.typeNotGranted : PadSignInOutcome.scopesLeftOut(leftOut)
        }
        let changedServer = settings.serverURL != address
        settings.server = address.absoluteString
        if settings.isOn {
            if fresh || changedServer || !isSignedIn || copy == nil { await restart(leftOut: fresh ? [] : nil) }
        } else {
            if fresh { scopesLeftOut = [] }
            settings.saveTo = .marfa
            await switching?.value
        }
    }

    /// Whether the store holds writes the server hasn't taken. A store that can't be read counts as holding them. The
    /// open copy must be closed first, since it writes the store.
    private func storeHoldsUnsentWrites() async -> Bool {
        guard let unsent = try? await files.unsent(store, settings.settledWrites) else { return true }
        return unsent.writes > 0
    }

    /// Reads the owner's name again, for the account row in Settings.
    func refreshAccountName() {
        guard let address = settings.serverURL else {
            accountName = nil
            return
        }
        let signIns = signIns
        Task { [weak self] in
            let name = await signIns.name(at: address)
            guard let self, self.settings.serverURL == address, self.isSignedIn else { return }
            self.accountName = name
        }
    }

    /// Opens the copy again with the sign-in kept now. The queue stays in the store. After a sign-in, `leftOut` is
    /// what its approval left out, which the pads show until a later sign-in or sign-out.
    private func restart(leftOut: [String]? = nil) async {
        await closeCopy()
        if let leftOut { scopesLeftOut = leftOut }
        problem = standingProblem
        start()
    }

    /// The problem that stays while the server answers.
    private var standingProblem: PadMarfaProblem? {
        if let setAside { return .copySetAside(keptEverything: setAside) }
        return scopesLeftOut.isEmpty ? nil : .scopesLeftOut(scopesLeftOut)
    }

    /// The open copy, waiting for it while it opens. Nil while signed out or when it couldn't open.
    func workingCopy() async -> WorkingCopy? {
        if let copy { return copy }
        return await opening?.value
    }

    /// The driver for `copy`. It fills the copy with the types the sign-in reaches, and leaves answered writes for the
    /// pads to clear. Each drain's answers reach the pads before the driver reads the queue again.
    private func makeDriver(for copy: WorkingCopy) -> CopyDriver {
        let beforeSettling = beforeSettling
        return CopyDriver(copy: copy, hydrating: CopyHydration(types: heldTypes, tier: .all),
                          answeredWrites: .clearedByApp, afterDrain: { [weak self] report in
                              await beforeSettling()
                              await self?.drained(report, from: copy)
                          })
    }

    private func drained(_ report: DrainReport, from copy: WorkingCopy) async {
        guard self.copy === copy else { return }
        await forgetNow(answered(report.verdicts), in: copy)
    }

    /// `setAside` is set when the copy opened on a store made by setting a damaged one aside. Such a store holds no
    /// copy, and Marfa sends nothing from a copy that isn't whole, so what it carried goes once the driver filled it.
    private func didOpen(_ copy: WorkingCopy, driver: CopyDriver, setAside: Bool?) {
        self.copy = copy
        self.driver = driver
        wasFollowing = false
        refreshNoteTypes()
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
            problem = .copySetAside(keptEverything: setAside)
        }
        fill()
        onOpen?()
        recoverSoon()
        refreshRecentNotes()
        releaseSpentKeys(of: driver)
    }

    /// The driver releases a write blocked on a spent key only in a drain of its own, so a store that kept one asks for
    /// a drain, once the look through the queue has withdrawn those whose text the person already saw.
    private func releaseSpentKeys(of driver: CopyDriver) {
        Task { [weak self] in
            await self?.recoveriesFinished()
            guard let self, self.driver === driver,
                  let writes = try? await self.queuedWrites(in: driver.copy),
                  writes.contains(where: { Self.spent($0.verdict) }) else { return }
            await driver.sendNow()
        }
    }

    private func handle(_ change: Change, from copy: WorkingCopy) {
        switch change.origin {
        case .answered(let answer):
            forget(answered([PadMarfaAnswer(answer)]), in: copy)
        case .stopped(let error), .queueNotDrained(let error):
            if let found = PadMarfaProblem(error) { problem = found }
        case .serverReachable, .queueDrained:
            serverAnswered()
            // Withdrawing a write needs the server, so one settled while it was out of reach is still in the queue.
            if !settings.settledWrites.isEmpty { recoverSoon() }
        case .refreshed(.hydrated):
            hydrated()
        case .refreshed(.catalog):
            refreshNoteTypes()
        default:
            break
        }
        onChange?(change)
        refreshRecentNotes()
    }

    /// Reads the newest notes again, once changes pause.
    func refreshRecentNotes() {
        notesRefresh?.cancel()
        notesRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self else { return }
            let notes = (try? await self.notes(limit: Self.recentNotesLimit)) ?? []
            guard !Task.isCancelled else { return }
            self.recentNotes = notes
        }
    }

    /// The driver fills the copy when it needs it, and stops sending after a refused key until a new sign-in. Once the
    /// copy follows again, the driver drains, and a fill the library asked for that failed is asked for again.
    private func handle(_ update: CopyUpdate) {
        let followed = wasFollowing
        wasFollowing = update.connection == .following
        switch update.connection {
        case .keyRefused: problem = .signedOut
        case .stopped(let error): if let found = PadMarfaProblem(error) { problem = found }
        case .following:
            serverAnswered()
            guard !followed, let driver else { break }
            Task { await driver.sendNow() }
            if fillFailed { fill() }
        default: break
        }
    }

    /// The server answers again, so a problem it caused is over. A replaced copy stays said while it is open.
    private func serverAnswered() {
        guard problem != .storeDamaged else { return }
        problem = standingProblem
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

    /// Asks for the fill the types need, unless one is running. The driver fills a copy that holds none by itself.
    private func fill() {
        guard filling == nil, let driver else { return }
        let types = heldTypes
        let filler = filler
        let generation = generation
        filling = Task { [weak self] in
            do {
                let whole = try await filler(driver, types)
                guard let self, self.generation == generation else { return }
                self.filling = nil
                self.fillFailed = false
                if whole { self.hydrated() }
            } catch {
                guard let self, self.generation == generation else { return }
                self.filling = nil
                self.fillFailed = true
                if let found = PadMarfaProblem(error) { self.problem = found }
            }
        }
    }

    /// The copy is whole: the pads send what waited for the type, and a look through the queue shows what Marfa held
    /// back. Marfa itself sends a write carried from a set-aside store when the copy was filled from the instance the
    /// write was made for, and holds it for another instance otherwise, which PadPad shows as not taken.
    private func hydrated() {
        hasHydrated = true
        refreshNoteTypes()
        // Said again, since a failed fill may have replaced the message.
        if let setAside { problem = .copySetAside(keptEverything: setAside) }
        onHydrate?()
        recoverSoon()
    }

    /// Hands answers to the pad and returns the writes the copy can forget.
    private func answered(_ verdicts: [DrainVerdict]) -> [String] {
        answered(verdicts.map(PadMarfaAnswer.init))
    }

    /// Only a write Marfa took is returned. A failure is never forgotten here: the look through the queue shows its
    /// text again first.
    private func answered(_ answers: [PadMarfaAnswer]) -> [String] {
        guard !answers.isEmpty else { return [] }
        for answer in answers { if let verdict = answer.verdict { record(verdict, for: answer.id) } }
        let taken = Set(answers.filter(\.wasTaken).map(\.id))
        let forget = (onAnswers?(answers) ?? []).filter(taken.contains)
        // Whether a write blocked on a spent key goes again, only the look through the queue tells.
        if answers.contains(where: { PadMarfaFailure($0.verdict) != nil }) { recoverSoon() }
        return forget
    }

    /// Why Marfa didn't take a write with this answer, or nil when it took it or may still. An answer alone doesn't say
    /// whether a write blocked on a spent key goes again, so it is nil for one.
    func failure(of verdict: Verdict?) -> PadMarfaFailure? {
        Self.spent(verdict) ? nil : PadMarfaFailure(verdict)
    }

    nonisolated static func spent(_ verdict: Verdict?) -> Bool {
        if case .blocked(.keySpent, _)? = verdict { true } else { false }
    }

    /// Whether the driver sends a write blocked on a spent key again: it releases each once, and while Off nothing
    /// releases it until Marfa is on again.
    private func goesAgain(_ write: QueuedWrite) -> Bool {
        guard Self.spent(write.verdict) else { return false }
        guard let driver else { return true }
        return driver.standings(of: [write])[write.id] != .blocked(.keySpent)
    }

    /// Why Marfa didn't take `write`, or nil when it took it or may still.
    private func failure(of write: QueuedWrite) -> PadMarfaFailure? {
        goesAgain(write) ? nil : PadMarfaFailure(write.verdict)
    }

    /// The one way a write Marfa didn't take leaves the queue, the look through the queue included: its text is safe
    /// elsewhere, as `reason` says at each call, so it goes once Marfa stops trying it, and is never shown again. Kept
    /// across launches. A write that holds the only copy of text a window shows stays, whatever the reason, as
    /// `onlyCopies` says. Returns the writes it settled.
    @discardableResult
    func settle(_ writes: Set<String>, because reason: PadMarfaRelease) -> Set<String> {
        let settling = writes.subtracting(onlyCopies?(writes) ?? [])
        guard !settling.isEmpty else { return [] }
        settings.settledWrites.formUnion(settling)
        recoverSoon()
        return settling
    }

    /// The settled writes in `writes` that never go to the server: one Marfa answered without taking that is still in
    /// the queue until a look through it withdraws it, and an unanswered one that waits on it. A write blocked only
    /// until a sign-in goes again, so it isn't one.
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
            case .blocked?, .dead?:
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
    /// forgotten. A write still unanswered, and one only a person can release, stays until a later look. A write
    /// blocked on a spent key counts as not taken only once the driver released it and Marfa blocked it again.
    private func recover(in copy: WorkingCopy) async {
        guard onFailure != nil else { return }
        let known = settings.settledWrites
        guard var writes = try? await queuedWrites(in: copy) else { return }
        // The driver notes a release after the queue shows it, so a write it released may read as blocked again until
        // a read that began after the note.
        var spentForGood = Set(writes.filter { Self.spent($0.verdict) && !goesAgain($0) }.map(\.id))
        if !spentForGood.isEmpty {
            guard let again = try? await queuedWrites(in: copy) else { return }
            writes = again
            spentForGood.formIntersection(writes.filter { Self.spent($0.verdict) }.map(\.id))
        }
        let failure = { (write: QueuedWrite) in
            Self.spent(write.verdict) && !spentForGood.contains(write.id) ? nil : PadMarfaFailure(write.verdict)
        }
        let gone = known.subtracting(writes.map(\.id))
        if !gone.isEmpty { settings.settledWrites.subtract(gone) }
        var keys: [String] = []
        var groups: [String: [QueuedWrite]] = [:]
        var grouped = Set<String>()
        for write in writes where !known.contains(write.id) && !Self.movesTrash(write.kind) {
            // A write waiting on a failed one is refused with it, so it is shown and taken with it.
            let joins = failure(write) != nil
                || (write.verdict == nil && !grouped.isDisjoint(with: write.dependsOn))
            guard joins else { continue }
            let key = write.itemId ?? write.id
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(write)
            grouped.insert(write.id)
        }
        for key in keys {
            guard let group = groups[key], let recovery = await recovery(of: group, failure: failure, in: copy)
            else { continue }
            // A pad learns of its write only once the write is queued, so writes Marfa answered before then would look
            // like no pad's. The look runs again once no write is on its way into the queue.
            guard writing == 0 else {
                recoversAfterWrite = true
                return
            }
            guard let onFailure, settings.settledWrites.isDisjoint(with: recovery.writes) else { continue }
            if let reason = onFailure(recovery) { settle(recovery.writes, because: reason) }
        }
        let trashLetGo = await tellTrashFailures(in: writes, known: known, failure: failure, copy: copy)
        let settled = settings.settledWrites
        var forget: [String] = []
        // Latest first, so a write goes before the one it depends on.
        for write in writes.reversed() where settled.contains(write.id) {
            switch write.verdict {
            case .refused?:
                _ = try? await copy.queue.discard(write.id)
            case nil, .blocked(.credentialRefused, _)?:
                break
            case .blocked?, .dead?:
                if let taken = try? await copy.queue.withdraw(write.id), !taken.isEmpty { recoversAgain = true }
            case .accepted?, .merged?, .conflicted?:
                forget.append(write.id)
            }
        }
        if !forget.isEmpty { _ = try? await copy.queue.forgetAnswered(ids: forget) }
        // A move to the Trash that was let go put its note back.
        if trashLetGo { onTrashChanged?() }
    }

    /// The title and text an item's failed writes carried, in queue order, and the item's own for what they didn't.
    private func recovery(of group: [QueuedWrite], failure failed: (QueuedWrite) -> PadMarfaFailure?,
                          in copy: WorkingCopy) async -> PadMarfaRecovery? {
        guard let failure = group.lazy.compactMap(failed).first else { return nil }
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
            createFailed: group.contains { $0.kind == .createItem && failed($0) != nil },
            failure: failure,
            title: properties[titleField].map { $0 ?? "" } ?? row?.title,
            body: properties[bodyField].map { $0 ?? "" } ?? row?.body)
    }

    // MARK: Trash

    /// Whether a write moves a note to or from the Trash, which carries no text.
    nonisolated static func movesTrash(_ kind: WriteKind) -> Bool {
        kind == .deleteItem || kind == .restoreItem
    }

    /// Tells once each move to or from the Trash that Marfa didn't take, and settles it, so the look through the queue
    /// lets it go: a refused one is discarded and a held one withdrawn, which puts the note back where it was. A move
    /// to the Trash of a note already there or gone did what it was for, so it goes without a word. Returns whether it
    /// let any move go.
    private func tellTrashFailures(in writes: [QueuedWrite], known: Set<String>,
                                   failure failed: (QueuedWrite) -> PadMarfaFailure?, copy: WorkingCopy) async -> Bool {
        var letGo = false
        for write in writes where Self.movesTrash(write.kind) && !known.contains(write.id) {
            guard let failure = failed(write),
                  !settle([write.id], because: .carriesNoText).isEmpty else { continue }
            letGo = true
            let code = PadTrashFailure.code(of: write.verdict)
            if write.kind == .deleteItem, case .refused(let refusal)? = write.verdict,
               refusal.trashed || code == "item_not_found" { continue }
            var name = write.itemId.flatMap { trashNames[$0] }
            if name == nil, let id = write.itemId, let row = try? await copy.items.get(id) {
                name = PadWorkspace.noteName(row)
            }
            onTrashFailure?(PadTrashFailure(restoring: write.kind == .restoreItem, name: name, failure: failure,
                                            code: code))
        }
        return letGo
    }

    /// Queues a move of a note to the Trash. It goes when Marfa answers, like every write.
    func moveToTrash(_ id: String, name: String) async throws {
        guard isSignedIn, let copy = await workingCopy() else { throw PadTrashProblem.signedOut }
        trashNames[id] = name
        _ = try await write(.trash(id), in: copy)
        refreshRecentNotes()
    }

    /// Queues a note's way back from the Trash. Marfa lists it in the Trash until it takes the restore.
    func restore(_ note: PadTrashedNote) async throws {
        guard isSignedIn, let copy = await workingCopy() else { throw PadTrashProblem.signedOut }
        trashNames[note.id] = note.name
        do {
            _ = try await write(.restore(note.id), in: copy)
        } catch let error as MarfaError where error.isKeyRefusal {
            throw PadTrashProblem.signedOut
        } catch {
            throw PadTrashProblem.notRestored
        }
        refreshRecentNotes()
        onTrashChanged?()
    }

    /// The notes of the notes' type in the Trash, newest first: a move still on its way shows only in the copy, and
    /// every other is read from Marfa, so the list needs the server. A note whose restore Marfa hasn't taken yet is left
    /// out.
    func trashedNotes() async throws -> [PadTrashedNote] {
        guard isSignedIn, let copy = await workingCopy() else { throw PadTrashProblem.signedOut }
        let type = settings.type
        var items: [Item] = []
        do {
            var cursor: String?
            repeat {
                let page = try await binReader(copy, type, cursor)
                items += page.items
                cursor = page.nextCursor
            } while cursor != nil
        } catch {
            Self.logger.error("trash: \(String(describing: error), privacy: .public)")
            if (error as? MarfaError)?.isKeyRefusal == true || problem == .signedOut { throw PadTrashProblem.signedOut }
            throw PadTrashProblem.offline
        }
        // A copy still filling can't list, and the server's bin already holds every move it answered.
        items += (try? await copy.items.list(ListFilters(types: [type], states: [.trashed])).rows) ?? []
        let restoring = (try? await queueReader(copy))?.filter { write in
            guard write.kind == .restoreItem else { return false }
            switch write.verdict {
            case nil, .blocked(.credentialRefused, _)?: return true
            default: return false
            }
        }.compactMap(\.itemId) ?? []
        var seen = Set(restoring)
        return items.compactMap { item -> PadTrashedNote? in
            guard item.type == type, item.state == .trashed, seen.insert(item.id).inserted else { return nil }
            return PadTrashedNote(id: item.id, name: PadWorkspace.noteName(item), trashedAt: item.trashedDate ?? item.updatedDate)
        }.sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) }
    }

    /// Clears answered writes the pad has handled, so the store doesn't grow with every edit.
    func forget(_ ids: [String], in copy: WorkingCopy) {
        guard !ids.isEmpty else { return }
        Task { _ = try? await copy.queue.forgetAnswered(ids: ids) }
    }

    /// Like `forget(_:in:)`, but done before it returns, so the pad reads the queue after it.
    func forgetNow(_ ids: [String], in copy: WorkingCopy) async {
        guard !ids.isEmpty else { return }
        _ = try? await copy.queue.forgetAnswered(ids: ids)
    }

    /// What a note window opens on: the note as the copy holds it, the fields its type keeps its title and text in,
    /// and the writes PadPad queued for it that the window holds as its own. It queues no write. Of the writes the
    /// copy's row shows, the window holds those that create or edit the note and may still reach Marfa: unanswered,
    /// held until a sign-in, or blocked on a spent key the driver sends again, not settled, and not among `others()`, the writes other pads and recovered drafts hold.
    /// `others` is asked after the last read, so a write a pad or draft took on during the reads stays theirs. A field
    /// the latest of those writes carries is safe while that write is. A field a settled write that may still reach
    /// Marfa sets last isn't safe until the window sends it. Any other field is safe as the row shows it. While a write
    /// to the note that Marfa didn't take and never sends is in the queue, the row shows its text, which is a draft's,
    /// was discarded, or is kept elsewhere, so the note doesn't open: not until a look through the queue withdraws it.
    /// Nil when the note isn't of the notes' type, or the copy or its queue can't be read, or the copy changed during
    /// the read.
    func open(note id: String, sparing others: () -> Set<String>) async -> PadMarfaOpen? {
        let start = generation
        guard let copy = await workingCopy() else { return nil }
        let fields = await fields(for: settings.type)
        guard let row = try? await copy.items.get(id), row.type == settings.type,
              let read = try? await queuedWrites(in: copy),
              self.copy === copy, generation == start else { return nil }
        let others = others()
        let settled = settings.settledWrites
        // An answer heard during the read is newer than the read.
        let writes = read.map { write in
            var known = write
            known.verdict = mirror[write.id]?.write.verdict ?? early[write.id] ?? write.verdict
            return known
        }
        let stuck = stuck(writes)
        let notTaken = writes.filter { write in
            guard write.itemId == id else { return false }
            if stuck.contains(write.id) { return true }
            switch write.verdict {
            case .blocked(.credentialRefused, _)?: return false
            case .blocked?: return !goesAgain(write)
            case .dead?: return true
            default: return false
            }
        }
        if !notTaken.isEmpty {
            recoverSoon()
            return notTaken.allSatisfy { settled.contains($0.id) } ? .withdrawing : .changeNotTaken
        }
        let shown = writes.filter { write in
            guard write.itemId == id else { return false }
            switch write.verdict {
            case nil, .blocked?, .dead?: return true
            default: return false
            }
        }
        let adopted = shown.filter { write in
            guard write.kind == .createItem || write.kind == .updateItem,
                  !settled.contains(write.id), !others.contains(write.id) else { return false }
            switch write.verdict {
            case nil, .blocked(.credentialRefused, _)?: return true
            default: return goesAgain(write)
            }
        }
        let adoptedIDs = Set(adopted.map(\.id))
        var lastTitle: String?
        var lastBody: String?
        for write in shown {
            let carried = PadMarfaFields(write, fields: fields)
            if carried.title != nil { lastTitle = write.id }
            if carried.body != nil { lastBody = write.id }
        }
        // A write queued before PadPad started goes before every write queued since.
        for write in adopted.reversed() where mirror[write.id] == nil {
            queuedBeforeLaunch -= 1
            var known = write
            if let verdict = early.removeValue(forKey: write.id) { known.verdict = verdict }
            mirror[write.id] = (known, queuedBeforeLaunch)
        }
        // A settled write that may still reach Marfa counts for no pad, so a field it sets last isn't safe until the
        // window sends it.
        let uncounted = Set(shown.filter { settled.contains($0.id) }.map(\.id))
        let rowHolds = { (last: String?) in last.map { !adoptedIDs.contains($0) && !uncounted.contains($0) } ?? true }
        var rowFields = PadMarfaFields()
        if rowHolds(lastTitle) { rowFields.title = row.title ?? "" }
        if rowHolds(lastBody) { rowFields.body = row.body ?? "" }
        return .note(PadMarfaOpening(row: row, fields: fields, writes: adopted, rowFields: rowFields,
                                     bodyUnsent: lastBody.map(uncounted.contains) ?? false))
    }

    /// The item as the copy holds it.
    func item(_ id: String, in copy: WorkingCopy) async throws -> Item? {
        try await reader(copy, id)
    }

    /// Every write the copy's queue holds. Brings what the library knows of the pads' writes up to date.
    func queuedWrites(in copy: WorkingCopy) async throws -> [QueuedWrite] {
        let start = order
        let writes = try await queueReader(copy)
        refresh(from: writes, readSince: start)
        return writes
    }

    /// Queues a pad's write in the copy, and remembers what it carries.
    func queue(_ write: PadMarfaWrite, in copy: WorkingCopy) async throws -> QueuedWrite {
        writing += 1
        defer {
            writing -= 1
            if writing == 0, recoversAfterWrite {
                recoversAfterWrite = false
                recoverSoon()
            }
        }
        var queued = try await self.write(write, in: copy)
        order += 1
        if let verdict = early.removeValue(forKey: queued.id) { queued.verdict = verdict }
        mirror[queued.id] = (queued, order)
        return queued
    }

    /// Queues `write` through the copy's driver, which sends it soon after.
    private func write(_ write: PadMarfaWrite, in copy: WorkingCopy) async throws -> QueuedWrite {
        guard let driver, driver.copy === copy else { throw MarfaError.closed(message: "the copy closed") }
        let writer = writer
        return try await driver.write { try await writer($0, write) }
    }

    /// The copy held `text` for `item` when a pad took it from there.
    func hold(_ text: PadMarfaText, on item: String) {
        hold(PadMarfaFields(text), on: item)
    }

    /// The copy held `fields` for `item` when a pad took them from there. A field left nil comes from the pad's writes.
    func hold(_ fields: PadMarfaFields, on item: String) {
        order += 1
        held[item] = (fields, order)
    }

    /// The title and text that are safe for `item`, from the copy's queue and Marfa's answers, never from what a pad
    /// remembers sending. Of `writes`, in the order they were queued, a write counts while it is unanswered or blocked
    /// and may still reach Marfa, unless it is in `excluding`, and once Marfa took it. A write that conflicted counts
    /// for the copy the server kept its text in, which holds the item as that write left it. Text a pad took from the
    /// copy counts too. Each field is the one the latest counting write that carries it left, since an edit carries
    /// only what changed. Nil while either field isn't known.
    func latest(on item: String, among writes: Set<String>, excluding: Set<String> = [],
                fields: (title: String, body: String)) -> PadMarfaText? {
        let found = safeFields(on: item, among: writes, excluding: excluding, fields: fields)
        guard let title = found.title, let body = found.body else { return nil }
        return PadMarfaText(title: title, body: body)
    }

    /// The fields a pad's write sets, if the library knows the write.
    func carried(by write: String, fields: (title: String, body: String)) -> PadMarfaFields? {
        mirror[write].map { PadMarfaFields($0.write, fields: fields) }
    }

    /// Each field `latest(on:among:excluding:fields:)` reads, nil while no counting write set it.
    func safeFields(on item: String, among writes: Set<String>, excluding: Set<String> = [],
                    fields: (title: String, body: String)) -> PadMarfaFields {
        let settled = settings.settledWrites
        var steps: [(order: Int, apply: (inout [String: PadMarfaFields]) -> Void)] = held.map { id, entry in
            (entry.order, { $0[id, default: PadMarfaFields()].take(entry.fields) })
        }
        // A write waiting on one Marfa didn't take, or on an unanswered one the caller leaves out, goes with it, so it
        // never counts.
        var doomed = Set<String>()
        for (id, entry) in mirror.sorted(by: { $0.value.order < $1.value.order }) {
            let verdict = entry.write.verdict
            let unanswered = verdict == nil || verdict.map { if case .blocked = $0 { true } else { false } } == true
            if failure(of: entry.write) != nil || (unanswered && excluding.contains(id))
                || !doomed.isDisjoint(with: entry.write.dependsOn) {
                doomed.insert(id)
            }
        }
        for id in writes {
            guard let (write, place) = mirror[id], let target = write.itemId else { continue }
            let carried = PadMarfaFields(write, fields: fields)
            switch write.verdict {
            case .accepted?, .merged?:
                steps.append((place, { $0[target, default: PadMarfaFields()].take(carried) }))
            case .conflicted(let copy?, _, _)?:
                steps.append((place, { $0[copy] = $0[target, default: PadMarfaFields()].taking(carried) }))
            case nil, .blocked?:
                guard !excluding.contains(id), !settled.contains(id), !doomed.contains(id) else { continue }
                steps.append((place, { $0[target, default: PadMarfaFields()].take(carried) }))
            default:
                continue
            }
        }
        var items: [String: PadMarfaFields] = [:]
        for step in steps.sorted(by: { $0.order < $1.order }) { step.apply(&items) }
        return items[item] ?? PadMarfaFields()
    }

    /// Notes an answer. An answer that settled a write stands.
    private func record(_ verdict: Verdict, for id: String) {
        if var entry = mirror[id] {
            guard !Self.isSettled(entry.write.verdict) else { return }
            entry.write.verdict = verdict
            mirror[id] = entry
        } else {
            early[id] = verdict
        }
    }

    /// Takes each write as a read of the queue shows it, such as an edit the core moved onto a conflict's copy, keeping
    /// its place and any answer that settled it. A write that left the queue goes, unless it was queued during the
    /// read or is the latest Marfa took for its item.
    private func refresh(from writes: [QueuedWrite], readSince start: Int) {
        let present = Set(writes.map(\.id))
        for write in writes {
            if var entry = mirror[write.id] {
                let known = entry.write.verdict
                entry.write = write
                // A write blocked on a spent key reads unanswered once the driver released it.
                if Self.isSettled(known) || (write.verdict == nil && !Self.spent(known)) { entry.write.verdict = known }
                mirror[write.id] = entry
            } else if let verdict = write.verdict {
                early[write.id] = verdict
            }
        }
        early = early.filter { present.contains($0.key) }
        // A copy a conflict made starts from the item as the writes before the conflict left it.
        var lastConflict: [String: Int] = [:]
        for entry in mirror.values {
            guard case .conflicted(_?, _, _)? = entry.write.verdict, let from = entry.write.itemId else { continue }
            lastConflict[from] = max(lastConflict[from] ?? 0, entry.order)
        }
        let gone = mirror.filter { !present.contains($0.key) && $0.value.order <= start }
        var later: [String: [Set<String>?]] = [:]
        for (id, entry) in gone.sorted(by: { $0.value.order > $1.value.order }) {
            guard let target = Self.taken(entry.write) else {
                mirror[id] = nil
                continue
            }
            let keys = Self.keys(of: entry.write)
            let covered = later[target, default: []].contains { other in
                guard let other else { return true }
                return keys.map { $0.isSubset(of: other) } ?? false
            }
            if covered, (lastConflict[target] ?? 0) < entry.order {
                mirror[id] = nil
            } else {
                later[target, default: []].append(keys)
            }
        }
    }

    /// The properties a write that Marfa took set on its item, or nil when it set all of them: a create, and a write
    /// that conflicted, whose copy holds the whole item.
    private static func keys(of write: QueuedWrite) -> Set<String>? {
        if write.kind == .createItem { return nil }
        if case .conflicted? = write.verdict { return nil }
        let set = (write.body["properties"]?.object?.members ?? []).map(\.key)
        let cleared = (write.body["clear_properties"]?.array ?? []).compactMap(\.string)
        return Set(set + cleared)
    }

    /// The item a write put its text in, if Marfa took it.
    private static func taken(_ write: QueuedWrite) -> String? {
        switch write.verdict {
        case .accepted?, .merged?: write.itemId
        case .conflicted(let sibling?, _, _)?: sibling
        default: nil
        }
    }

    private static func isSettled(_ verdict: Verdict?) -> Bool {
        switch verdict {
        case nil, .blocked?: false
        default: true
        }
    }

    /// The fields a type keeps its title and text in, from the catalog, else Marfa's usual names.
    func fields(for type: String) async -> (title: String, body: String) {
        guard let copy, let itemType = try? await copy.catalog.itemType(type) else { return ("title", "body") }
        return (itemType.titleField ?? "title", itemType.bodyField ?? "body")
    }

    /// The label of the notes' type, as Save as shows it. Nil when the copy doesn't know the type.
    func typeLabel() async -> String? {
        guard let copy = await workingCopy() else { return nil }
        return (try? await copy.catalog.itemType(settings.type))?.label
    }

    /// The notes: items of the notes' type in the library and the feed, newest first, whichever app made them.
    /// With a `limit`, only that many of the newest, which the copy picks.
    func notes(limit: Int? = nil) async throws -> [Item] {
        guard let copy = await workingCopy() else { return [] }
        let filters = ListFilters(types: [settings.type], limit: limit.map(UInt32.init))
        let rows = try await copy.items.list(filters, sort: Sort(field: .updatedAt, direction: .descending)).rows
        return Self.newestFirst(rows)
    }

    /// The notes that match `query`, newest first.
    func searchNotes(_ query: String) async throws -> [Item] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try await notes() }
        guard let copy = await workingCopy() else { return [] }
        return Self.newestFirst(try await copy.search(trimmed, filters: SearchFilters(types: [settings.type]))
            .rows.map(\.item))
    }

    /// One note, to open in its own window. Nil when it isn't in the copy, or isn't of the notes' type.
    func note(_ id: String) async throws -> Item? {
        guard let copy = await workingCopy(), let item = try await copy.items.get(id), item.type == settings.type
        else { return nil }
        return item
    }

    /// Saves new notes as `type`. The copy opens again so it holds the type; a sign-in that can't write it shows
    /// `grantLacksType`, and the person signs in again from Settings.
    func chooseType(_ type: String) async {
        guard type != settings.type else { return }
        settings.setType(type)
        if settings.isOn, copy != nil || opening != nil { await restart() }
    }

    /// Reads the types a note can be saved as from the open copy: those it knows that have a body field, by label.
    private func refreshNoteTypes() {
        guard let copy else { return }
        Task { [weak self] in
            guard let types = try? await copy.catalog.itemTypes(), let self, self.copy === copy else { return }
            self.noteTypeChoices = Self.noteTypes(in: types)
        }
    }

    /// The types among `types` that have a body field, so a note's text has somewhere to go, by label.
    nonisolated static func noteTypes(in types: [ItemType]) -> [ItemType] {
        types.filter { $0.bodyField != nil }
            .sorted { ($0.label ?? $0.id).localizedStandardCompare($1.label ?? $1.id) == .orderedAscending }
    }

    nonisolated static func newestFirst(_ items: [Item]) -> [Item] {
        items.sorted { lhs, rhs in
            let left = lhs.updatedDate ?? .distantPast, right = rhs.updatedDate ?? .distantPast
            return left == right ? lhs.id > rhs.id : left > right
        }
    }

    enum SignOutResult: Equatable {
        case signedOut
        /// The person kept the copy and its unsent changes.
        case kept
        /// A step failed. The copy opens again with every write it held.
        case failed
    }

    /// Signs out: reads the writes the server hasn't taken, asks the person when there are some, ends the sign-in, and
    /// removes the copy, losing exactly the writes shown. Save to returns to This Mac.
    func signOut(confirming confirm: @MainActor (_ pads: Int) async -> Bool) async -> SignOutResult {
        guard let address = settings.serverURL else { return .signedOut }
        _ = await opening?.value
        var confirmed = false
        if let driver {
            if let result = await close(driver, confirming: confirm) { return result }
            confirmed = true
        }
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
        if !confirmed, unsent.writes > 0, !(await confirm(unsent.pads)) {
            start()
            return .kept
        }
        let outcome: SignOutOutcome
        do {
            outcome = try await signIns.signOut(of: address)
        } catch {
            start()
            return .failed
        }
        isSignedIn = false
        signOutNotice = outcome == .notConfirmed ? Self.unconfirmedSignOutNotice : nil
        do {
            try await unsent.remove()
        } catch {
            problem = PadMarfaProblem(error) ?? .unavailable
            return .failed
        }
        mirror = [:]
        early = [:]
        held = [:]
        _ = onLocalDraft?(false)
        settings.forgetCopy()
        accountName = nil
        scopesLeftOut = []
        problem = nil
        settings.saveTo = .thisMac
        await switching?.value
        return .signedOut
    }

    /// Closes the open copy for signing out, keeping the store for the library to remove once the sign-in ended. The
    /// driver is held first, so a drain running ends and its answers reach the pads, and no drain changes the writes
    /// the person is asked about. Nil once the copy closed; otherwise the result, with the copy still open.
    private func close(_ driver: CopyDriver, confirming confirm: @MainActor (_ pads: Int) async -> Bool) async
        -> SignOutResult? {
        await driver.hold()
        let settled = settings.settledWrites
        do {
            while true {
                let losing = Unsent.losing(try await driver.copy.queue.all(), settled: settled)
                if !losing.isEmpty, !(await confirm(Unsent.pads(losing))) {
                    driver.resume()
                    return .kept
                }
                let shown = Set(losing.map(\.id))
                // The driver asks again only when a write stands differently from what it last asked about.
                let result = try await driver.signOut(store: store, using: nil, removingStore: false) { question in
                    Set(Unsent.losing(question.writes, settled: settled).map(\.id)).isSubset(of: shown)
                        ? .keepStore : .cancel
                }
                if result != .canceled { return nil }
            }
        } catch {
            await closeCopy()
            problem = PadMarfaProblem(error) ?? .unavailable
            start()
            return .failed
        }
    }

    /// Signs out for Reset App, then restores every Marfa setting.
    func reset(confirming confirm: @MainActor (_ pads: Int) async -> Bool) async -> SignOutResult {
        let result = await signOut(confirming: confirm)
        if result == .signedOut { settings.reset() }
        return result
    }

    /// Closes the copy. A drain of a store kept while Off is canceled, and what it didn't send stays in the store. A
    /// drain the open copy's driver is running ends first, so its answers reach the pads.
    private func closeCopy() async {
        generation += 1
        let copy = await opening?.value ?? copy
        let driver = driver
        opening = nil
        // The answers of a drain the driver is running reach the pads while they still follow the copy.
        await driver?.hold()
        draining?.cancel()
        await draining?.value
        draining = nil
        recoveryTask?.cancel()
        await recoveryTask?.value
        recoveryTask = nil
        recoversAgain = false
        for task in following { task.cancel() }
        following = []
        filling?.cancel()
        filling = nil
        fillFailed = false
        setAside = nil
        self.copy = nil
        self.driver = nil
        hasHydrated = false
        notesRefresh?.cancel()
        notesRefresh = nil
        recentNotes = []
        noteTypeChoices = []
        if let copy { await closer(copy, driver) }
    }
}
