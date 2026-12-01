import Foundation
import Marfa
import MarfaTesting
import Synchronization
import Testing
@testable import Pad

/// Replays seeded random walks of what a person, another device and the server can do, and checks after every step
/// that PadPad lost no typed text, overwrote no other device's change, sent no text the person discarded, queued no
/// write on opening a note, and never says a pad is kept while its text is only in a write Marfa didn't take.
@MainActor
@Suite struct MarfaInterleavingTests {
    static let length = 12
    /// The seeds to walk from, set with `PAD_WALK_SEED` as a comma-separated list of decimal or 0x-prefixed numbers.
    static let seeds: [UInt64] = {
        let parts = ProcessInfo.processInfo.environment["PAD_WALK_SEED"]?.split(separator: ",") ?? []
        let listed: [UInt64] = parts.compactMap { part -> UInt64? in
            let text = part.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "")
            return text.hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text)
        }
        return listed.isEmpty ? [0x5EED_2025] : listed
    }()
    /// The walks from each seed, set with `PAD_WALK_WALKS`.
    static let walks = ProcessInfo.processInfo.environment["PAD_WALK_WALKS"].flatMap { Int($0) } ?? 400

    @Test func everyWalkKeepsTypedTextAndOtherDevicesChanges() async throws {
        var tally = WalkTally()
        // Floors that depend on a step the walk can skip as not possible start from a fixed walk, so they hold on every
        // seed: here, Marfa answering while a send reads the queue.
        do {
            let walk = try await Walk()
            defer { walk.cleanUp() }
            let named = Self.queueReadWalk.map(\.rawValue).joined(separator: ", ")
            if let failure = try await walk.run(Self.queueReadWalk) {
                Issue.record("The fixed queue-read walk failed: \(failure)\nSteps: \(named)")
                return
            }
            Self.recordSpentKeyLeaks(of: walk, "The fixed queue-read walk\nSteps: \(named)")
            tally.add(walk)
        }
        for seed in Self.seeds {
            var random = SeededRandom(seed: seed)
            var seedTally = WalkTally()
            for index in 0..<Self.walks {
                // Every other walk starts from a pad Marfa already holds, so another device has something to change.
                let start: [WalkStep] = index.isMultiple(of: 2) ? [] : [.typeBelow, .pause, .take]
                let steps = start + (0..<Self.length).map { _ in WalkStep.pick(using: &random) }
                let walk = try await Walk()
                defer { walk.cleanUp() }
                let named = steps.map(\.rawValue).joined(separator: ", ")
                if let failure = try await walk.run(steps) {
                    Issue.record("Walk \(index) from seed \(seed) failed: \(failure)\nSteps: \(named)")
                    return
                }
                Self.recordSpentKeyLeaks(of: walk, "Walk \(index) from seed \(seed)\nSteps: \(named)")
                seedTally.add(walk)
                if walk.unmodeled != nil { seedTally.unmodeled += 1 }
            }
            print("Interleavings from seed \(seed): \(Self.walks) walks of \(Self.length) random steps, \(seedTally.description)")
            tally.add(seedTally)
        }
        print("Interleavings: \(Self.seeds.count) seeds, \(Self.seeds.count * Self.walks) walks, \(tally.description)")
        // A walk that can't reach the server's answers or another device proves little.
        #expect(tally.verdicts["conflicted", default: 0] > 0)
        #expect(tally.verdicts["merged", default: 0] > 0)
        #expect(tally.recovered > 0)
        #expect(tally.relaunches > 0)
        #expect(tally.rejoins > 0)
        #expect(tally.answeredDuringSend > 0)
        #expect(tally.clearedDuringSend > 0)
        #expect(tally.lateCopies > 0)
        #expect(tally.lateReads > 0)
        #expect(tally.answeredDuringQueueRead > 0)
        #expect(tally.answeredDuringWrite > 0)
        #expect(tally.draftChoices > 0)
        #expect(tally.notesOpened > 0)
        #expect(tally.broughtForward > 0)
        #expect(tally.discards > 0)
        #expect(tally.verdicts["keySpent", default: 0] > 0)
        #expect(tally.unmodeled * 4 < Self.seeds.count * Self.walks, "too few walks reach the end the fake can model")
    }

    /// The walk the floor on answers during a queue read starts from: Marfa refuses an edit while a send reads the queue.
    nonisolated static let queueReadWalk: [WalkStep] = [.typeBelow, .pause, .take, .typeBelow, .pause, .queueRefused, .clear]

    /// Reports the two ways a write held back for a spent key shows on marfa-swift 0.0.110 as known issues, so every
    /// other leak and every other unsafe text still fails the walk. Both come from the same cause: the release has no
    /// call that takes such a write out of the queue, so the copy's row keeps showing the write's text.
    /// - Discarded text reaches Marfa: a note window opens on the row and typing there sends it as the person's own.
    /// - A note window counts text as safe in Marfa that only the spent-key write carries: the window opens on the row
    ///   and takes its text as its own. Nothing is lost, because the recovered draft holds the text.
    /// Adopting the marfa-swift release whose Discard can withdraw spent-key writes closes both; then remove this.
    static func recordSpentKeyLeaks(of walk: Walk, _ name: String) {
        if !walk.spentKeyLeaks.isEmpty {
            withKnownIssue("Discard can't withdraw a write held back for a spent key on marfa-swift 0.0.110") {
                Issue.record("\(name): the discarded \(walk.spentKeyLeaks.joined(separator: ", ")) reached Marfa")
            }
        }
        if !walk.spentKeyOnlyTexts.isEmpty {
            withKnownIssue("A write held back for a spent key stays in the queue on marfa-swift 0.0.110") {
                let words = walk.spentKeyOnlyTexts.joined(separator: ", ")
                Issue.record("\(name): a note window counts \(words) as safe in Marfa, but only a spent-key write carries it")
            }
        }
    }

    /// Walks that reach each way PadPad once broke a promise.
    nonisolated static let known: [[WalkStep]] = [
        // Another device renames the pad while the person types a new first line.
        [.typeBelow, .pause, .take, .type, .rename, .pause, .take],
        // Another device renames the pad while the person types further down.
        [.typeBelow, .pause, .take, .typeBelow, .rename, .pause, .take],
        // Another device adds to the text while the person types in it.
        [.typeBelow, .pause, .take, .typeBelow, .editBody, .pause, .take],
        // Marfa refuses the draft after it cleared, after a New Draft, after a relaunch.
        [.typeBelow, .pause, .clear, .refuse],
        [.typeBelow, .pause, .take, .typeBelow, .pause, .newDraft, .refuse],
        [.typeBelow, .pause, .quit, .dead],
        // Marfa stops trying a write on the pad the person is looking at, and the person saves again.
        [.typeBelow, .pause, .block, .type, .save, .take],
        [.typeBelow, .pause, .take, .typeBelow, .pause, .dead, .quit, .save, .take],
        // Marfa stops trying a send typed over another device's rename, and the person saves again. The held row shows
        // the unanswered save over the rename, so an edit after it that went on the held version would overwrite it.
        [.typeBelow, .pause, .take, .editBody, .type, .rename, .pause, .dead, .save, .type, .pause],
        // Marfa turns off before it answers the draft, the draft clears, and then Marfa refuses it.
        [.typeBelow, .pause, .off, .clear, .refuse],
        // Marfa turns off and on again around more typing, and the pad goes on in the same item.
        [.typeBelow, .pause, .take, .off, .typeBelow, .on, .pause, .take],
        // Marfa refuses the hidden pad's draft, turns off, and the draft clears.
        [.typeBelow, .pause, .refuse, .off, .clear],
        // Marfa refuses an edit to a pad it holds, turns off, the draft clears, and Marfa turns on again.
        [.typeBelow, .pause, .take, .typeBelow, .pause, .refuse, .off, .clear, .on, .typeBelow, .pause, .take],
        // Marfa refuses an edit to a pad it holds, turns off and on again, and the pad goes on in its item.
        [.typeBelow, .pause, .take, .typeBelow, .pause, .refuse, .off, .on, .pause, .take],
        // Marfa refuses an edit while a typing send waits on its read, refuses that send too, and the draft clears.
        [.typeBelow, .pause, .take, .typeBelow, .pause, .sendRefused, .refuse, .clear],
        // The same, with Save waiting on its read when Marfa refuses the write it was sending again.
        [.typeBelow, .pause, .take, .typeBelow, .pause, .sendRefused, .saveRefused, .refuse, .clear],
        // The draft clears after Marfa refused an edit while a send waited on its read.
        [.typeBelow, .pause, .take, .typeBelow, .pause, .sendRefusedCleared],
        // The person takes back what a send waiting on its read carries, and the draft's time away ends.
        [.typeBelow, .pause, .take, .sendCleared],
        // Marfa answers an edit with a copy PadPad reads late and refuses the next edit, and the draft's time away ends
        // before and after PadPad reads the copy.
        [.typeBelow, .pause, .take, .conflictRefused, .clear, .readCopy, .clear],
        // The same, with Save and a quit before PadPad reads the copy.
        [.typeBelow, .pause, .take, .conflictRefused, .save, .readCopy, .take],
        [.typeBelow, .pause, .take, .conflictRefused, .quit, .take],
        // Marfa refuses an edit while a send reads the queue, and the draft's time away ends.
        [.typeBelow, .pause, .take, .typeBelow, .pause, .queueRefused, .clear],
        // Marfa answers a write before the pad learns of it, and the draft's time away ends.
        [.typeBelow, .pause, .take, .writeAnswered, .clear],
        [.writeAnswered, .writeAnswered, .clear],
        [.type, .sendRefused, .type, .clear, .clear, .editBody, .typeBelow, .newDraft, .rename, .save, .writeAnswered, .newDraft],
        // Another device changes a copy PadPad reads late, and the person saves the refused pad.
        [.typeBelow, .pause, .take, .conflictRefused, .take, .rename, .pause, .block, .pause, .editBody, .type, .readCopy,
         .block, .typeBelow, .save],
        // Drafts stay on this Mac: the draft clears as a local draft does, or Save sends it to the Saved place.
        [.keepDrafts, .typeBelow, .pause, .clear],
        [.keepDrafts, .typeBelow, .save, .take, .typeBelow, .pause, .take, .clear],
        [.keepDrafts, .typeBelow, .save, .refuse, .clear],
        // A pad Marfa holds goes on in its item after Drafts changes, and choosing Feed sends a local draft.
        [.typeBelow, .pause, .take, .keepDrafts, .typeBelow, .pause, .take, .clear],
        [.keepDrafts, .typeBelow, .sendDrafts, .pause, .take],
        [.keepDrafts, .typeBelow, .off, .clear, .on],
        // Off and on again return Drafts to the choice before, whichever it was.
        [.libraryDrafts, .typeBelow, .pause, .take, .off, .on, .typeBelow, .pause, .take],
        [.keepDrafts, .typeBelow, .save, .take, .off, .typeBelow, .on, .pause, .take, .clear],
        [.savedFeed, .keepDrafts, .typeBelow, .save, .take, .libraryDrafts, .typeBelow, .pause, .take],
        // Opening the quick pad's own note brings the quick pad forward instead of a second pad.
        [.typeBelow, .pause, .take, .openNote, .typeBelow, .pause, .take],
        // A window shows the copy a conflict made before the quick pad reads it, so the quick pad starts a new item.
        [.typeBelow, .pause, .take, .conflictRefused, .openNote, .typeNote, .readCopy, .pause, .take],
        // A note window opens on the item a conflict left, whose copy shows the other device's text and not the write
        // that conflicted, and typing there keeps the other device's change.
        [.typeBelow, .pause, .take, .type, .conflictRefused, .off, .typeNote, .on, .saveAs, .openNote, .pause, .typeNote,
         .type, .pause, .take],
        // A note window opened on the quick pad's earlier item, typed in on both sides, around Off and on again.
        [.typeBelow, .pause, .take, .newDraft, .typeBelow, .type, .pause, .take, .openNote, .typeNote, .typeBelow,
         .pause, .take, .off, .typeNote, .on, .pause, .take],
        // A note window Marfa refuses, and one saved as a file while Marfa is off, after which the note opens again.
        [.typeBelow, .pause, .take, .newDraft, .typeBelow, .type, .pause, .take, .openNote, .typeNote, .pause, .refuse,
         .clear],
        [.typeBelow, .pause, .take, .newDraft, .typeBelow, .type, .pause, .take, .openNote, .typeNote, .off, .saveDrafts,
         .on, .openNote, .typeNote, .pause, .take],
        // A note window opens on an item whose copy shows text Marfa refused, after the quick pad cleared.
        [.typeBelow, .pause, .take, .type, .sendDrafts, .sendCleared, .rename, .typeNote, .type, .sendRefusedCleared,
         .type, .openNote, .savedFeed, .writeAnswered, .on],
        // Another device's note opens in a window, is typed in on both sides, and survives Off and a conflict.
        [.noteElsewhere, .openNote, .typeNote, .pause, .take, .typeBelow, .pause, .take, .openNote, .typeNote, .off,
         .on, .pause, .take],
        [.typeBelow, .pause, .take, .noteElsewhere, .openNote, .typeNote, .pause, .refuse, .typeNote, .pause, .take],
        // A note window opens on an item whose copy shows writes Marfa gave up on or refused, after another device
        // changed it, and sends nothing.
        [.typeBelow, .pause, .take, .take, .editBody, .type, .dead, .type, .sendDrafts, .editBody, .editBody, .rename,
         .block, .newDraft, .openNote],
        [.typeBelow, .pause, .take, .type, .queueRefused, .libraryDrafts, .take, .editBody, .typeNote, .openNote, .clear,
         .libraryDrafts, .openNote, .take, .savedFeed],
        // The person discards text Marfa gave up on, then opens the note, whose copy still shows it. Opening sends
        // nothing; typing in the window makes the text the person's again.
        [.typeBelow, .pause, .take, .typeBelow, .pause, .dead, .discard, .openNote, .pause, .take, .clear],
        [.typeBelow, .pause, .take, .typeBelow, .pause, .dead, .discard, .openNote, .typeNote, .pause, .take],
        [.typeBelow, .pause, .take, .typeBelow, .pause, .block, .discard, .openNote, .typeNote, .pause, .take],
        // The person discards text Marfa held back for a spent key, and opens the note, which sends nothing.
        [.typeBelow, .pause, .take, .typeBelow, .pause, .keySpent, .discard, .openNote, .pause, .take, .clear],
        // The person discards text Marfa refused, and opens the note offline while another device renames it.
        [.typeBelow, .pause, .take, .typeBelow, .pause, .refuse, .discard, .openNote, .rename, .take],
        [.typeBelow, .pause, .take, .typeBelow, .pause, .newDraft, .openNote, .take, .typeNote, .pause, .take],
    ]

    @Test(arguments: known) func aKnownWalkKeepsItsPromises(_ steps: [WalkStep]) async throws {
        let walk = try await Walk()
        defer { walk.cleanUp() }
        if let failure = try await walk.run(steps) { Issue.record("\(failure)") }
        #expect(walk.unmodeled == nil, "the fake can't model this walk: \(walk.unmodeled ?? "")")
        Self.recordSpentKeyLeaks(of: walk, steps.map(\.rawValue).joined(separator: ", "))
    }

    /// The person discards text Marfa held back for a spent key, opens the note, whose copy still shows that text, and
    /// types there, which sends it. Known on marfa-swift 0.0.110; adopting the release whose Discard withdraws the
    /// write makes this pass, and the known issue then fails the test until it is removed.
    @Test func discardedTextHeldBackForASpentKeyStaysOutOfMarfa() async throws {
        let walk = try await Walk()
        defer { walk.cleanUp() }
        let steps: [WalkStep] = [.typeBelow, .pause, .take, .typeBelow, .pause, .keySpent, .discard, .openNote, .typeNote,
                                 .pause, .take]
        if let failure = try await walk.run(steps) { Issue.record("\(failure)") }
        withKnownIssue("Discard can't withdraw a write held back for a spent key on marfa-swift 0.0.110") {
            #expect(walk.spentKeyLeaks.isEmpty, "the discarded \(walk.spentKeyLeaks) reached Marfa")
        }
    }
}

/// One thing a person, another device or the server does.
enum WalkStep: String, CaseIterable {
    case type, typeBelow, pause
    case take, refuse, block, dead
    /// Marfa holds the pad's writes back because the key that sent them is spent, so they can't be sent again safely.
    case keySpent
    case editBody, rename
    case clear, newDraft, save, saveAs, saveDrafts, quit, off, on
    /// The person starts a new draft and discards the quick pad's text when asked.
    case discard
    /// Marfa takes or refuses the pad's earlier writes while a send, typed or saved, waits on its read of the item.
    case sendTaken, sendRefused, saveRefused
    /// The draft's time away ends while a send waits on its read, after the person took back what it carries.
    case sendCleared
    /// Marfa refuses the pad's earlier writes while a send waits on its read, and then the draft's time away ends.
    case sendRefusedCleared
    /// Another device changes the text while the pad sends two edits; Marfa answers the first with a copy PadPad reads
    /// only later, and refuses the second.
    case conflictRefused
    /// PadPad reads the copies conflicts made that it hasn't read yet.
    case readCopy
    /// Marfa refuses the pad's writes while a send reads the copy's queue.
    case queueRefused
    /// Marfa answers the pad's writes, the one just queued among them, before the pad learns of that write.
    case writeAnswered
    /// The person sets Drafts to Keep until cleared, so a new draft stays on this Mac until Save sends it.
    case keepDrafts
    /// The person sets Drafts back to Feed, so a draft kept on this Mac goes to Marfa.
    case sendDrafts
    /// The person sets Drafts to Library.
    case libraryDrafts
    /// The person switches Saved between Library and Feed.
    case savedFeed
    /// The person opens a note from History or All Notes: the quick pad's own item, one it left for a conflict copy,
    /// or any other note the server holds.
    case openNote
    /// The person types in the last note window opened.
    case typeNote
    /// Another device makes a note, which PadPad can then open.
    case noteElsewhere

    var weight: Int {
        switch self {
        case .type, .pause, .take: 6
        case .typeBelow, .editBody, .rename, .typeNote: 4
        case .saveAs, .sendTaken, .sendRefused, .saveRefused, .sendCleared, .sendRefusedCleared, .keySpent: 1
        case .queueRefused, .writeAnswered: 1
        default: 2
        }
    }

    static func pick(using random: inout SeededRandom) -> WalkStep {
        let total = allCases.reduce(0) { $0 + $1.weight }
        var roll = Int(random.next() % UInt64(total))
        for step in allCases {
            if roll < step.weight { return step }
            roll -= step.weight
        }
        return .type
    }
}

/// SplitMix64, so every run replays the same walks.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

struct WalkTally: CustomStringConvertible {
    var steps = 0
    var skipped = 0
    var relaunches = 0
    var rejoins = 0
    var recovered = 0
    var elsewhere = 0
    var answeredDuringSend = 0
    var clearedDuringSend = 0
    var lateCopies = 0
    var lateReads = 0
    var answeredDuringQueueRead = 0
    var answeredDuringWrite = 0
    var draftChoices = 0
    var notesOpened = 0
    var broughtForward = 0
    var discards = 0
    /// Walks that stopped where the fake can't follow the core.
    var unmodeled = 0
    var verdicts: [String: Int] = [:]

    @MainActor mutating func add(_ walk: Walk) {
        steps += walk.performed
        answeredDuringSend += walk.answeredDuringSend
        clearedDuringSend += walk.clearedDuringSend
        skipped += walk.skipped
        relaunches += walk.relaunches
        rejoins += walk.rejoins
        recovered += walk.recoveredDrafts
        elsewhere += walk.elsewhere
        lateCopies += walk.lateCopies
        lateReads += walk.lateReads
        answeredDuringQueueRead += walk.answeredDuringQueueRead
        answeredDuringWrite += walk.answeredDuringWrite
        draftChoices += walk.draftChoices
        notesOpened += walk.notesOpened
        broughtForward += walk.broughtForward
        discards += walk.discards
        for (name, count) in walk.server.verdictCounts { verdicts[name, default: 0] += count }
    }

    mutating func add(_ other: WalkTally) {
        steps += other.steps
        skipped += other.skipped
        relaunches += other.relaunches
        rejoins += other.rejoins
        recovered += other.recovered
        elsewhere += other.elsewhere
        answeredDuringSend += other.answeredDuringSend
        clearedDuringSend += other.clearedDuringSend
        lateCopies += other.lateCopies
        lateReads += other.lateReads
        answeredDuringQueueRead += other.answeredDuringQueueRead
        answeredDuringWrite += other.answeredDuringWrite
        draftChoices += other.draftChoices
        notesOpened += other.notesOpened
        broughtForward += other.broughtForward
        discards += other.discards
        unmodeled += other.unmodeled
        verdicts.merge(other.verdicts, uniquingKeysWith: +)
    }

    var description: String {
        let answers = verdicts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        return "\(steps) steps run, \(skipped) skipped as not possible, \(elsewhere) edits on another device, "
            + "\(relaunches) relaunches, \(rejoins) times Marfa turned on again after Off, "
            + "\(answeredDuringSend) answers and \(clearedDuringSend) clears while a send read the item, "
            + "\(answeredDuringQueueRead) answers while a send read the queue, "
            + "\(answeredDuringWrite) answers before the pad learned of its write, "
            + "\(lateCopies) conflict copies read late (\(lateReads) late reads), "
            + "\(draftChoices) Drafts choices, \(notesOpened) note windows opened, "
            + "\(broughtForward) opens that brought a linked pad forward, \(discards) discards, "
            + "\(recovered) drafts shown again, \(unmodeled) walks stopped where the fake can't follow the core; "
            + "PadPad's writes answered: \(answers)"
    }
}

/// Stands in for the server: judges each write field by field against the version it was based on, as Marfa merges,
/// and holds what the server took. Another device's writes are always taken; PadPad's get the walk's outcome.
final class ModelServer: Sendable {
    enum Outcome: Sendable { case take, hold, refuse, block, keySpent, dead }

    struct Row: Sendable {
        var version: Int
        /// The fields at each version the server took.
        var history: [Int: [String: String]]
        var fields: [String: String] { history[version] ?? [:] }
    }

    private struct State {
        var rows: [String: Row] = [:]
        var outcome: Outcome = .hold
        var foreign: Set<String> = []
        /// Conflicted writes waiting for the copy the server keeps their text in.
        var conflicts: [String: [String: String]] = [:]
        var siblings: [String: String] = [:]
        var verdictCounts: [String: Int] = [:]
    }

    private let state = Mutex(State())

    var outcome: Outcome {
        get { state.withLock { $0.outcome } }
        set { state.withLock { $0.outcome = newValue } }
    }

    var verdictCounts: [String: Int] { state.withLock { $0.verdictCounts } }

    func row(_ id: String) -> Row? { state.withLock { $0.rows[id] } }

    /// Every title and body the server holds, conflict copies included.
    var texts: [String] { state.withLock { $0.rows.values.flatMap { $0.fields.values } } }

    func markForeign(_ id: String) { state.withLock { _ = $0.foreign.insert(id) } }

    func isForeign(_ id: String) -> Bool { state.withLock { $0.foreign.contains(id) } }

    /// The conflicted writes whose copies the server hasn't made yet, with the text each copy holds.
    func takeConflicts() -> [String: [String: String]] {
        state.withLock { held in
            defer { held.conflicts = [:] }
            return held.conflicts
        }
    }

    func sibling(_ id: String, for write: String) { state.withLock { $0.siblings[write] = id } }

    func verdict(for write: QueuedWrite) -> Verdict? {
        state.withLock { held in
            let foreign = held.foreign.contains(write.id)
            if let sibling = held.siblings.removeValue(forKey: write.id) {
                held.verdictCounts["conflicted", default: 0] += 1
                return .conflicted(siblingId: sibling, fields: ["body"])
            }
            if !foreign {
                switch held.outcome {
                case .hold: return nil
                case .refuse:
                    held.verdictCounts["refused", default: 0] += 1
                    return .refused(Refusal(reason: "refused", code: "invalid_properties"))
                case .block:
                    held.verdictCounts["blocked", default: 0] += 1
                    return .blocked(reason: .failingAlone)
                case .keySpent:
                    held.verdictCounts["keySpent", default: 0] += 1
                    return .blocked(reason: .keySpent)
                case .dead:
                    held.verdictCounts["dead", default: 0] += 1
                    return .dead
                case .take: break
                }
            }
            guard let verdict = Self.take(write, into: &held) else { return nil }
            if !foreign {
                let name = switch verdict {
                case .merged: "merged"
                default: "accepted"
                }
                held.verdictCounts[name, default: 0] += 1
            }
            return verdict
        }
    }

    private static func take(_ write: QueuedWrite, into held: inout State) -> Verdict? {
        var properties: [String: String] = [:]
        for name in write.body["clear_properties"]?.array ?? [] {
            if let name = name.string { properties[name] = "" }
        }
        for member in write.body["properties"]?.object?.members ?? [] {
            if let value = member.value.string { properties[member.key] = value }
        }
        guard let id = write.itemId else { return .accepted }
        switch write.kind {
        case .createItem:
            held.rows[id] = Row(version: 1, history: [1: properties.filter { !$0.value.isEmpty }])
            return .accepted
        case .updateItem:
            guard var row = held.rows[id] else { return .refused(Refusal(reason: "no such item", code: "not_found")) }
            let base = write.baseVersion.map { Int($0) } ?? row.version
            let read = row.history[base] ?? row.fields
            let current = row.fields
            // The fields this write changes against what it read, and those someone else changed since. Both sides
            // moving a field collide, even to the same value.
            let changes = properties.filter { (read[$0.key] ?? "") != $0.value }
            let moved = Set(current.keys).union(read.keys).filter { (read[$0] ?? "") != (current[$0] ?? "") }
            let clashing = changes.filter { moved.contains($0.key) }
            if !clashing.isEmpty {
                held.conflicts[write.id] = current.merging(properties) { $1 }.filter { !$0.value.isEmpty }
                return nil
            }
            var fields = current
            for (name, value) in changes { fields[name] = value.isEmpty ? nil : value }
            row.version += 1
            row.history[row.version] = fields
            held.rows[id] = row
            return moved.isEmpty ? .accepted : .merged(fields: changes.keys.sorted())
        default:
            // Tags and edges leave the item's version as it is, as in the fake copy.
            return .accepted
        }
    }
}

/// One walk: a fresh PadPad over a fake copy whose server is a `ModelServer`.
@MainActor
final class Walk {
    let server = ModelServer()
    private(set) var fixture: MarfaFixture
    private var fixtures: [MarfaFixture]
    private var typed: [String] = []
    /// Tokens another device wrote that the server took.
    private var theirs: [String] = []
    private var pendingTheirs: [String: String] = [:]
    private var nextToken = 1
    private var heardServer = 0
    private var clock = Date(timeIntervalSince1970: 1_790_113_017)
    private(set) var performed = 0
    private(set) var skipped = 0
    private(set) var relaunches = 0
    private(set) var rejoins = 0
    private(set) var recoveredDrafts = 0
    private(set) var elsewhere = 0
    private(set) var answeredDuringSend = 0
    private(set) var clearedDuringSend = 0
    private(set) var lateCopies = 0
    private(set) var lateReads = 0
    private(set) var answeredDuringQueueRead = 0
    private(set) var answeredDuringWrite = 0
    private(set) var draftChoices = 0
    private(set) var notesOpened = 0
    private(set) var broughtForward = 0
    private(set) var discards = 0
    /// Words the person discarded, which must never reach the server.
    private var discarded: [String] = []
    /// The discarded words a write Marfa held back for a spent key still carried, which marfa-swift 0.0.110 can't take
    /// out of the queue.
    private var discardedWithSpentKey: Set<String> = []
    /// Discarded words that reached the server through a write held back for a spent key: the one leak this release
    /// knows, which the walk reports as a known issue. Adopting the marfa-swift release whose Discard withdraws such a
    /// write closes it.
    private(set) var spentKeyLeaks: [String] = []
    /// Typed words a note window counts as safe in Marfa while only a write held back for a spent key carries them,
    /// the second known issue of the same cause. Nothing is lost, as the recovered draft holds the text.
    private(set) var spentKeyOnlyTexts: [String] = []
    /// The Drafts choice before Off, which On returns to.
    private var setupBeforeOff: MarfaSetup = .feed
    /// A promise broken in the middle of a step, which the next check reports.
    private var broken: String?
    /// Why the walk stopped early: the fake refused a drain it can't answer as the core does, such as a conflict whose
    /// copy a later edit of PadPad's continues (`edit-follows-copy`). What the walk did up to there still holds.
    private(set) var unmodeled: String?

    init() async throws {
        fixture = try await MarfaFixture(setup: .feed, reopens: true)
        fixtures = [fixture]
        let server = server
        fixture.fake.verdict = { server.verdict(for: $0) }
        fixture.pad.drafts.explainedClearing = true
        listen()
    }

    func cleanUp() {
        for fixture in fixtures.reversed() { fixture.silence() }
        fixtures.first?.cleanUp()
    }

    /// Runs `steps`, then turns Marfa on if it is off and lets every write be answered, and returns the first broken
    /// promise.
    func run(_ steps: [WalkStep]) async throws -> String? {
        for (index, step) in steps.enumerated() {
            do {
                if try await perform(step) { performed += 1 } else { skipped += 1 }
            } catch is FakeCopyError where unmodeled != nil {
                return nil
            }
            if unmodeled != nil { return nil }
            if let broken = try await check(final: false) { return "after step \(index + 1) (\(step.rawValue)): \(broken)" }
        }
        if isOff {
            _ = try await perform(.on)
            if let broken = try await check(final: false) { return "after turning Marfa on: \(broken)" }
        }
        if !fixture.reads.hidden.isEmpty {
            _ = try await perform(.readCopy)
            if let broken = try await check(final: false) { return "after reading the copies conflicts made: \(broken)" }
        }
        do {
            for _ in 0..<3 { try await drain(.take) }
        } catch is FakeCopyError where unmodeled != nil {
            return nil
        }
        if unmodeled != nil { return nil }
        if let broken = try await check(final: true) { return "after the last answers: \(broken)" }
        return nil
    }

    private var pad: PadDocument { fixture.pad }
    private var isOff: Bool { fixture.settings.setup == .off }
    /// The note windows this launch opened.
    private var noteWindows: [PadDocument] { fixture.workspace.documents.filter { $0.marfa != nil } }

    /// Whether moving away from the quick pad would ask the person, which a test can't answer. A pad kept in Marfa
    /// sends first, which it can't while Marfa refused it, its item is gone, or it waits to read Marfa's copy.
    private var padWouldAsk: Bool {
        guard pad.keepsInMarfa else { return pad.isDirty }
        guard !pad.marfaHoldsText(), let link = pad.marfaLink else { return false }
        return link.refused || link.deletedElsewhere || link.awaitingCopy
    }

    private func token(_ prefix: String) -> String {
        defer { nextToken += 1 }
        return "\(prefix)\(nextToken)z"
    }

    private func perform(_ step: WalkStep) async throws -> Bool {
        guard !pad.isBusy else { return false }
        switch step {
        case .typeBelow:
            let word = token("t")
            typed.append(word)
            pad.text += pad.text.isEmpty ? "Trip\n\(word)" : "\n\(word)"
        case .type:
            let word = token("t")
            typed.append(word)
            if pad.text.isEmpty {
                pad.text = word
            } else if let end = pad.text.firstIndex(of: "\n") {
                pad.text = pad.text[..<end] + " " + word + pad.text[end...]
            } else {
                pad.text += " " + word
            }
        case .pause:
            let waiting = ([fixture.pause] + noteWindows.compactMap { $0.marfaPause as? ManualPause }).filter(\.isWaiting)
            guard !waiting.isEmpty else { return false }
            for pause in waiting { pause.fire() }
        case .take: try await drain(.take)
        case .refuse: try await drain(.refuse)
        case .block: try await drain(.block)
        case .keySpent: try await drain(.keySpent)
        case .dead: try await drain(.dead)
        case .editBody, .rename:
            return try await writeElsewhere(renaming: step == .rename)
        case .clear:
            await clear()
        case .sendTaken, .sendRefused, .sendCleared, .sendRefusedCleared:
            guard pad.keepsInMarfa, let id = pad.marfaLink?.itemID, pad.marfaLink?.refused != true else { return false }
            let answer: ModelServer.Outcome? = switch step {
            case .sendTaken: .take
            case .sendRefused, .sendRefusedCleared: .refuse
            default: nil
            }
            if answer != nil { guard try await hasUnansweredWrite(on: id) else { return false } }
            let word = token("t")
            typed.append(word)
            pad.text += "\n\(word)"
            duringRead(of: id) { walk in
                if let answer { try await walk.answerDuringRead(answer) }
                guard step == .sendCleared, walk.pad.text.hasSuffix("\n\(word)") else { return }
                // The person deletes the word they typed, so it is theirs to let go.
                walk.pad.text.removeLast(word.count + 1)
                walk.typed.removeAll { $0 == word }
                walk.clearDuringSend()
            }
            fixture.pause.fire()
            await fixture.idle()
            fixture.reads.after = nil
            if step == .sendRefusedCleared {
                try await quiesce()
                await clear()
            }
        case .saveRefused:
            guard pad.keepsInMarfa, let id = pad.marfaLink?.itemID, try await hasUnansweredWrite(on: id) else { return false }
            duringRead(of: id) { walk in try await walk.answerDuringRead(.refuse) }
            await pad.saveToMarfa()
            fixture.reads.after = nil
        case .conflictRefused:
            return try await conflictRefused()
        case .readCopy:
            // A closed copy tells nothing, so the pad reads Marfa's copy only while Marfa is on.
            guard !fixture.reads.hidden.isEmpty, fixture.library.copy != nil else { return false }
            let copies = fixture.reads.hidden.sorted()
            fixture.reads.hidden = []
            for copy in copies {
                let expected = heardServer + 1
                fixture.fake.send(Change(origin: .server(event: "item.created", cursor: "\(nextToken)"), itemId: copy,
                                         edgeId: nil))
                try await waitUntil("the pad to hear Marfa's copy") { [weak self] in (self?.heardServer ?? 0) >= expected }
            }
            lateReads += 1
        case .queueRefused:
            guard pad.keepsInMarfa, let id = pad.marfaLink?.itemID, pad.marfaLink?.refused != true,
                  try await hasUnansweredWrite(on: id) else { return false }
            let word = token("t")
            typed.append(word)
            pad.text += "\n\(word)"
            fixture.reads.queueAfter = { [weak self] in
                guard let self else { return }
                self.fixture.reads.queueAfter = nil
                if try await self.answer(.refuse) { self.answeredDuringQueueRead += 1 }
            }
            fixture.pause.fire()
            await fixture.idle()
            fixture.reads.queueAfter = nil
        case .writeAnswered:
            guard pad.keepsInMarfa, pad.marfaLink?.refused != true else { return false }
            let word = token("t")
            typed.append(word)
            pad.text += pad.text.isEmpty ? "Trip\n\(word)" : "\n\(word)"
            let outcome: ModelServer.Outcome = nextToken.isMultiple(of: 2) ? .take : .refuse
            fixture.reads.writeAfter = { [weak self] _ in
                guard let self else { return }
                self.fixture.reads.writeAfter = nil
                if try await self.answer(outcome) { self.answeredDuringWrite += 1 }
            }
            fixture.pause.fire()
            await fixture.idle()
            fixture.reads.writeAfter = nil
        case .newDraft:
            guard !padWouldAsk else { return false }
            pad.newFile(now: clock)
            try await waitUntil("the new draft to start") { [pad] in !pad.isBusy }
        case .discard:
            return try await discard()
        case .save:
            if pad.keepsInMarfa || pad.savesToMarfa {
                guard pad.marfaLink != nil || pad.isDirty else { return false }
                await pad.saveToMarfa()
            } else {
                guard pad.url != nil || pad.isDirty else { return false }
                pad.save()
            }
        case .saveAs:
            guard pad.url != nil || !pad.text.isEmpty else { return false }
            await pad.saveAs()
        case .saveDrafts:
            let drafts = fixture.workspace.documents.filter(\.isDirty)
            guard !drafts.isEmpty else { return false }
            for draft in drafts { draft.save() }
        case .quit:
            guard !padWouldAsk, !fixture.workspace.documents.contains(where: \.isDirty) else { return false }
            guard await fixture.workspace.prepareToTerminate() else { return false }
            recoveredDrafts += fixture.recovered.count
            fixture = try await MarfaFixture(setup: fixture.settings.setup, reopens: true,
                                             relaunching: fixture)
            fixtures.append(fixture)
            relaunches += 1
            listen()
            await fixture.library.keptWritesDrained()
        case .off:
            guard !isOff else { return false }
            setupBeforeOff = fixture.settings.setup
            fixture.settings.setup = .off
            try await waitUntil("the copy to close") { [fixture] in fixture.library.copy == nil }
            await fixture.library.switching?.value
            await fixture.library.keptWritesDrained()
        case .keepDrafts:
            guard [.feed, .library].contains(fixture.settings.setup) else { return false }
            fixture.settings.setup = .untilCleared
            draftChoices += 1
        case .sendDrafts:
            guard [.untilCleared, .library].contains(fixture.settings.setup) else { return false }
            fixture.settings.setup = .feed
            draftChoices += 1
        case .libraryDrafts:
            guard [.feed, .untilCleared].contains(fixture.settings.setup) else { return false }
            fixture.settings.setup = .library
            draftChoices += 1
        case .savedFeed:
            fixture.settings.saved = fixture.settings.saved == .library ? .feed : .library
            draftChoices += 1
        case .openNote:
            return try await openNote()
        case .noteElsewhere:
            guard fixture.library.copy != nil else { return false }
            let word = token("o")
            let write = try await fixture.fake.copy.items.create(
                Draft(type: "core.note", properties: ["title": "Elsewhere", "body": .string("Note\n\(word)")], tier: .library))
            server.markForeign(write.id)
            pendingTheirs[write.id] = word
            elsewhere += 1
            try await drain(.hold)
        case .typeNote:
            guard let window = noteWindows.last, !window.isBusy else { return false }
            let word = token("t")
            typed.append(word)
            window.text += window.text.isEmpty ? "Trip\n\(word)" : "\n\(word)"
        case .on:
            guard isOff else { return false }
            fixture.settings.setup = setupBeforeOff
            try await waitUntil("the copy to hydrate") { [fixture] in
                fixture.library.copy != nil && fixture.library.hasHydrated
            }
            rejoins += 1
        }
        try await quiesce()
        return true
    }

    /// Opens one of the notes PadPad knows, picked from the order their items were first written, so a walk replays.
    /// A note another pad holds must bring that pad forward; any other opens in a window of its own.
    private func openNote() async throws -> Bool {
        guard fixture.settings.isOn, fixture.library.copy != nil, fixture.library.hasHydrated else { return false }
        var candidates: [String] = []
        for id in fixture.fake.writes.compactMap(\.itemId) where !candidates.contains(id) {
            if server.row(id) != nil || pad.linkedMarfaNotes.contains(id) { candidates.append(id) }
        }
        guard !candidates.isEmpty else { return false }
        let id = candidates[nextToken % candidates.count]
        nextToken += 1
        let linked = fixture.workspace.marfaDocuments.first { $0.linkedMarfaNotes.contains(id) }
        let before = fixture.workspace.documents.map(ObjectIdentifier.init)
        let queuedBefore = Set(fixture.fake.writes.map(\.id))
        await fixture.workspace.openNote(id)
        let opened = fixture.workspace.documents.filter { !before.contains(ObjectIdentifier($0)) }
        await idle()
        // Opening a note is read-only.
        if let write = fixture.fake.writes.first(where: { !queuedBefore.contains($0.id) }) {
            broken = broken ?? "opening \(id) queued \(write.kind) \(write.id)"
        }
        if linked != nil {
            guard opened.isEmpty else {
                broken = broken ?? "opening \(id), which a pad holds, opened another window"
                return true
            }
            broughtForward += 1
        }
        for window in opened {
            window.marfaPause = ManualPause()
            window.resolveUnsavedChanges = { [weak self, weak window] in
                self?.broken = self?.broken ?? "the note window asked what to do with “\(window?.text ?? "")”"
                return .cancel
            }
            notesOpened += 1
        }
        try await quiesce()
        return true
    }

    /// Starts a new draft and discards the quick pad's text, which only a question lets go.
    private func discard() async throws -> Bool {
        guard padWouldAsk else { return false }
        let shown = pad.text
        pad.resolveUnsavedChanges = { .discard }
        pad.newFile(now: clock)
        try await waitUntil("the new draft to start") { [pad] in !pad.isBusy }
        watchQuestions()
        try await quiesce()
        // What still reaches the server, or the person, isn't discarded: text an unanswered write carries, or a draft,
        // window or file shows.
        let kept = server.texts + unsettled() + local()
        let gone = typed.filter { word in shown.contains(word) && !kept.contains { $0.contains(word) } }
        typed.removeAll { gone.contains($0) }
        discarded += gone
        let spent = try await fixture.queued().filter { write in
            if case .blocked(.keySpent, _)? = write.verdict { return true }
            return false
        }.flatMap { write in (write.body["properties"]?.object?.members ?? []).compactMap(\.value.string) }
        discardedWithSpentKey.formUnion(gone.filter { word in spent.contains { $0.contains(word) } })
        discards += 1
        return true
    }

    /// Waits until every step any pad queued for Marfa has finished.
    private func idle() async {
        while true {
            await fixture.idle()
            let sends = noteWindows.compactMap(\.marfaSending)
            for send in sends { _ = await send.value }
            if noteWindows.compactMap(\.marfaSending) == sends { return }
        }
    }

    /// Closes the pad and shows it after its time away.
    private func clear() async {
        let local = !pad.keepsInMarfa && pad.url == nil
        let shown = pad.text
        clock += 10_000
        pad.close(now: clock)
        await fixture.idle()
        pad.showCurrent(now: clock.addingTimeInterval(901))
        // A local draft clears as drafts do, as the person was told: text only it held, and never queued for Marfa,
        // is theirs to let go. Marfa takes what PadPad queued, or PadPad shows it again.
        if local, pad.text.isEmpty {
            let reachable = server.texts + self.local() + unanswered() + queued()
            typed.removeAll { word in shown.contains(word) && !reachable.contains { $0.contains(word) } }
        }
    }

    /// Runs `action` once, when the pad's next send has read the item and before the read returns.
    private func duringRead(of id: String, _ action: @escaping @MainActor (Walk) async throws -> Void) {
        fixture.reads.after = { [weak self] read in
            guard let self, read == id else { return }
            self.fixture.reads.after = nil
            try await action(self)
        }
    }

    /// Whether the copy's queue holds a write of PadPad's to `id` that the server hasn't answered.
    private func hasUnansweredWrite(on id: String) async throws -> Bool {
        try await fixture.queued().contains { $0.itemId == id && $0.verdict == nil && !server.isForeign($0.id) }
    }

    /// Answers the queued writes with `outcome` while a send waits on its read, and waits until the pad acted on the
    /// answers. Nothing here waits on the pad's sends, since one of them is waiting on this.
    private func answerDuringRead(_ outcome: ModelServer.Outcome) async throws {
        let answered = try await answer(outcome)
        await fixture.library.recoveriesFinished()
        if answered { answeredDuringSend += 1 }
    }

    /// Answers the queued writes with `outcome` and waits until the pad heard every answer, waiting neither on the pad's
    /// sends nor on a look through the queue, since one of them may be waiting on this. True when it answered a write.
    private func answer(_ outcome: ModelServer.Outcome) async throws -> Bool {
        server.outcome = outcome
        defer { server.outcome = .hold }
        let report = try await drainFake()
        let answered = report.verdicts.map(\.id)
        for id in answered {
            try await waitUntil("the pad to hear the answer to \(id)") { [fixture] in fixture.answers.contains(id) }
        }
        return !answered.isEmpty
    }

    /// Drains the fake, noting where it refuses to answer as the core would.
    private func drainFake() async throws -> DrainReport {
        do {
            return try await fixture.fake.copy.queue.drain()
        } catch let error as FakeCopyError {
            unmodeled = unmodeled ?? error.localizedDescription
            throw error
        }
    }

    /// Another device changes the item's text while the pad sends two edits on the version it read. Marfa takes the
    /// other device's change, answers the first edit with a copy that holds its text, which PadPad reads only at a later
    /// step, and refuses the second.
    private func conflictRefused() async throws -> Bool {
        guard pad.keepsInMarfa, !pad.isBusy, let link = pad.marfaLink, let id = link.itemID, !link.refused,
              !link.awaitingCopy, let row = server.row(id),
              !fixture.fake.writes.contains(where: { $0.itemId == id && $0.verdict == nil }),
              let held = try await fixture.fake.copy.items.get(id) else { return false }
        let word = token("o")
        let edit = Edit(properties: ["body": .string((row.fields["body"] ?? "") + "\n" + word)], baseVersion: held.version)
        let write = try await fixture.fake.copy.items.update(id, edit)
        server.markForeign(write.id)
        pendingTheirs[write.id] = word
        elsewhere += 1
        for round in 0..<2 {
            let typedWord = token("t")
            typed.append(typedWord)
            pad.text += "\n\(typedWord)"
            if round == 1 {
                // The second edit also renames the pad, so it changes the title, which the conflict didn't copy, and
                // doesn't continue onto the copy, which the fake can't model.
                guard pad.rename(to: "Note \(typedWord)") else {
                    broken = broken ?? "the pad couldn't take a new name"
                    return true
                }
            }
            fixture.pause.fire()
            await fixture.idle()
        }
        try await drain(.take, lateCopy: true)
        return true
    }

    /// Ends the pad's time away while a send waits on its read. The pad mustn't clear while the send is on its way.
    private func clearDuringSend() {
        let document = pad.documentID
        clock += 10_000
        pad.close(now: clock)
        pad.showCurrent(now: clock.addingTimeInterval(901))
        clearedDuringSend += 1
        if pad.documentID != document { broken = broken ?? "the pad cleared while a send was on its way" }
    }

    /// Counts the server's changes the library tells, so a step can wait for the pad to hear them.
    private func listen() {
        watchQuestions()
        let forward = fixture.library.onChange
        fixture.library.onChange = { [weak self] change in
            if case .server = change.origin { self?.heardServer += 1 }
            forward?(change)
        }
    }

    /// A step that expected no question and got one says why, instead of waiting for an answer.
    private func watchQuestions() {
        fixture.pad.resolveUnsavedChanges = { [weak self] in
            guard let self else { return .cancel }
            let link = pad.marfaLink
            let safe = link.flatMap { link in
                link.itemID.flatMap { id in
                    link.fields.flatMap { fixture.library.latest(on: id, among: link.writes, fields: $0) }
                }
            }
            broken = broken ?? "the pad asked what to do with “\(pad.text)” titled “\(pad.marfaTitle)”, "
                + "refused \(link?.refused ?? false), awaiting \(link?.awaitingCopy ?? false), "
                + "item \(link?.itemID ?? "none"), safe \(safe.map { "“\($0.title)” “\($0.body)”" } ?? "unknown"), "
                + "deleted \(link?.deletedElsewhere ?? false), writes \(link?.writes.sorted() ?? []), "
                + "failed \(link?.failed.sorted() ?? []), recovered \(fixture.recovered.count), "
                + "server \(server.texts)"
            return .cancel
        }
    }

    private func quiesce() async throws {
        for _ in 0..<3 {
            await idle()
            await fixture.library.recoveriesFinished()
        }
    }

    /// Drains the queue with `outcome` for PadPad's writes, makes the copies conflicts keep, and waits until the pad
    /// heard every answer and acted on it. While Marfa is off, PadPad hears answers only when it opens the store to
    /// send what it kept, so the step ends with that.
    ///
    /// With `lateCopy`, only the first write that conflicts gets a copy, PadPad's working copy hides it until a later
    /// step reads it, and Marfa refuses PadPad's writes after it.
    private func drain(_ outcome: ModelServer.Outcome, lateCopy: Bool = false) async throws {
        guard fixture.library.copy != nil || isOff else { return }
        server.outcome = outcome
        defer { server.outcome = .hold }
        var answered: [String] = []
        for _ in 0..<4 {
            let report = try await drainFake()
            answered += report.verdicts.map(\.id)
            var conflicts = server.takeConflicts()
            guard !conflicts.isEmpty else { break }
            if lateCopy {
                let order = fixture.fake.writes.map(\.id)
                let place = { (id: String) in order.firstIndex(of: id) ?? .max }
                if let first = conflicts.keys.min(by: { place($0) < place($1) }) {
                    conflicts = conflicts.filter { $0.key == first }
                }
                server.outcome = .refuse
            }
            for (write, fields) in conflicts.sorted(by: { $0.key < $1.key }) {
                let copy = try await fixture.fake.copy.items.create(
                    Draft(type: "core.note", properties: JSONObject(fields.sorted { $0.key < $1.key }.map { ($0.key, JSONValue.string($0.value)) }), tags: ["pad"],
                          tier: .feed))
                server.markForeign(copy.id)
                let item = try #require(copy.itemId)
                server.sibling(item, for: write)
                if lateCopy {
                    fixture.reads.hidden.insert(item)
                    lateCopies += 1
                }
            }
        }
        if isOff {
            server.outcome = .hold
            fixture.library.start()
            await fixture.library.keptWritesDrained()
        } else {
            for id in answered {
                try await waitUntil("the pad to hear the answer to \(id)") { [fixture] in fixture.answers.contains(id) }
            }
        }
        try await quiesce()
        // Another device's change reaches PadPad from the server once the server took it.
        var changed: [String] = []
        for (id, word) in pendingTheirs {
            guard let write = fixture.fake.writes.first(where: { $0.id == id }), let verdict = write.verdict else { continue }
            pendingTheirs[id] = nil
            switch verdict {
            case .accepted, .merged:
                // A rename replaces the other device's own earlier title.
                if word.hasPrefix("r") { theirs.removeAll { $0.hasPrefix("r") } }
                theirs.append(word)
                if let item = write.itemId { changed.append(item) }
            default: break
            }
        }
        // A closed copy tells nothing; the pad reads the item again when Marfa turns on.
        for item in changed where !isOff {
            let expected = heardServer + 1
            fixture.fake.send(Change(origin: .server(event: "item.updated", cursor: "\(nextToken)"), itemId: item,
                                     edgeId: nil))
            try await waitUntil("the pad to hear the other device") { [weak self] in (self?.heardServer ?? 0) >= expected }
        }
        try await quiesce()
    }

    /// Another device changes the pad's item on the version the server holds.
    private func writeElsewhere(renaming: Bool) async throws -> Bool {
        guard pad.keepsInMarfa, let id = pad.marfaLink?.itemID, let row = server.row(id),
              !fixture.fake.writes.contains(where: { $0.itemId == id && $0.verdict == nil }),
              let held = try await fixture.fake.copy.items.get(id) else { return false }
        let word = token(renaming ? "r" : "o")
        let edit = if renaming {
            Edit(properties: ["title": .string("Trip \(word)")], baseVersion: held.version)
        } else {
            Edit(properties: ["body": .string((row.fields["body"] ?? "") + "\n" + word)], baseVersion: held.version)
        }
        let write = try await fixture.fake.copy.items.update(id, edit)
        server.markForeign(write.id)
        pendingTheirs[write.id] = word
        elsewhere += 1
        try await drain(.hold)
        return true
    }

    /// The text the person can still reach: every pad and draft PadPad shows, and every file saved.
    private func local() -> [String] {
        var texts = fixture.workspace.allDocuments.map(\.text)
        let files = FileManager.default.enumerator(at: fixture.root, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard ["md", "txt", "markdown"].contains(url.pathExtension),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            texts.append(text)
        }
        return texts
    }

    /// The text of every write PadPad queued, whatever became of it.
    private func queued() -> [String] {
        fixture.fake.writes.filter { !server.isForeign($0.id) }.flatMap { write in
            (write.body["properties"]?.object?.members ?? []).compactMap(\.value.string)
        }
    }

    /// The text of writes the server hasn't answered yet, which are still on their way.
    private func unanswered() -> [String] {
        fixture.fake.writes.filter { $0.verdict == nil }.flatMap { write in
            (write.body["properties"]?.object?.members ?? []).compactMap(\.value.string)
        }
    }

    private func check(final: Bool) async throws -> String? {
        if let broken { return broken }
        if final {
            recoveredDrafts += fixture.recovered.count
        }
        let held = server.texts
        let reachable = held + local() + (final ? [] : unanswered())
        if let lost = typed.first(where: { word in !reachable.contains { $0.contains(word) } }) {
            return "the typed \(lost) is in no pad, draft, file or Marfa item"
        }
        if let lost = theirs.first(where: { word in !held.contains { $0.contains(word) } }) {
            return "the other device's \(lost) was overwritten"
        }
        for sent in discarded where held.contains(where: { $0.contains(sent) }) {
            guard discardedWithSpentKey.contains(sent) else { return "the discarded \(sent) reached Marfa" }
            if !spentKeyLeaks.contains(sent) { spentKeyLeaks.append(sent) }
        }
        // At most one open pad per Marfa note.
        var holders: [String: String] = [:]
        for document in fixture.workspace.marfaDocuments {
            let name = document.isQuickPad ? "the quick pad" : "a note window"
            for note in document.linkedMarfaNotes {
                if let other = holders[note] { return "\(other) and \(name) both hold \(note)" }
                holders[note] = name
            }
        }
        // Whenever a pad counts its text as safe in Marfa, the server holds it or a write that may still reach the
        // server carries it, whatever the pad remembers sending.
        for document in fixture.workspace.marfaDocuments
        where document.keepsInMarfa && document.marfaLink != nil && document.marfaHoldsText() {
            let pending = held + unsettled()
            let name = document.isQuickPad ? "the quick pad" : "a note window"
            let spent = spentKeyTexts()
            for word in typed where document.text.contains(word) && !pending.contains(where: { $0.contains(word) }) {
                // A note window opened on the row of a quick pad's spent-key write takes that text as its own, and the
                // recovered draft still holds it. Any other text, or the quick pad itself, fails.
                guard !document.isQuickPad, spent.contains(where: { $0.contains(word) }) else {
                    return "\(name) counts its text as safe in Marfa but \(word) is only in a write Marfa didn’t take"
                }
                if !spentKeyOnlyTexts.contains(word) { spentKeyOnlyTexts.append(word) }
            }
            // Another device may have renamed the item since Marfa took the title the pad shows, whether the pad or
            // another device gave it, which leaves nothing of the person's lost.
            let title = document.marfaTitle
            if !title.isEmpty, !(pending + taken()).contains(title) {
                return "\(name) counts its title “\(title)” as safe in Marfa but only a write Marfa didn’t take holds it"
            }
        }
        return nil
    }

    /// The text of writes Marfa holds back because the key that sent them is spent.
    private func spentKeyTexts() -> [String] {
        fixture.fake.writes.filter { write in
            if case .blocked(.keySpent, _)? = write.verdict { return true }
            return false
        }.flatMap { write in
            (write.body["properties"]?.object?.members ?? []).compactMap(\.value.string)
        }
    }

    /// The text of every write Marfa took, the pad's or another device's.
    private func taken() -> [String] {
        fixture.fake.writes.filter { write in
            switch write.verdict {
            case .accepted?, .merged?, .conflicted(_?, _, _)?: return true
            default: return false
            }
        }.flatMap { write in
            (write.body["properties"]?.object?.members ?? []).compactMap(\.value.string)
        }
    }

    /// The text of writes that may still reach the server: unanswered, or held back by something other than a failure,
    /// not let go, and not waiting on a write that won't reach it.
    private func unsettled() -> [String] {
        let settled = fixture.library.settings.settledWrites
        var stopped = Set<String>()
        var pending: [QueuedWrite] = []
        for write in fixture.fake.writes {
            if PadMarfaFailure(write.verdict) != nil || !stopped.isDisjoint(with: write.dependsOn) {
                stopped.insert(write.id)
                continue
            }
            switch write.verdict {
            case nil, .blocked(.credentialRefused, _)?:
                if !settled.contains(write.id) { pending.append(write) }
            default:
                break
            }
        }
        return pending.flatMap { write in
            (write.body["properties"]?.object?.members ?? []).compactMap(\.value.string)
        }
    }
}
