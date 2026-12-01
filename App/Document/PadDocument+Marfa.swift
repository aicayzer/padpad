import Foundation
import Marfa

/// Waits for a pause in typing before the quick pad sends its text. Tests fire it by hand.
@MainActor
protocol PadTypingPause: AnyObject {
    /// Runs `action` once typing pauses, replacing an action still waiting.
    func restart(_ action: @escaping @MainActor () -> Void)
    func cancel()
}

@MainActor
final class PadTimedPause: PadTypingPause {
    private let delay: Duration
    private var waiting: Task<Void, Never>?

    init(delay: Duration = .seconds(1)) {
        self.delay = delay
    }

    func restart(_ action: @escaping @MainActor () -> Void) {
        waiting?.cancel()
        let delay = delay
        waiting = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            action()
        }
    }

    func cancel() {
        waiting?.cancel()
        waiting = nil
    }
}

/// What a pad sends: its title and its text.
struct PadMarfaText: Equatable {
    var title: String
    var body: String
}

extension PadMarfaText {
    /// The title and text an item holds.
    init(_ row: Item) {
        self.init(title: row.title ?? "", body: row.body ?? "")
    }
}

/// The item a quick-pad draft is kept in, and the writes the pad queued for it. What is safe is read from those
/// writes in the copy's queue and Marfa's answers, never from here.
@MainActor
final class PadMarfaLink {
    /// Nil until the first text is queued.
    var itemID: String?
    /// The item's version the pad's text was typed on. Edits on any other version are sent as read on this one,
    /// so the server merges them.
    var typedOn: Int64 = 0
    /// The fields the item's type keeps its title and text in, known once the pad first sends.
    var fields: (title: String, body: String)?
    var tier: Tier
    /// The item left the copy, by a delete elsewhere. PadPad stops sending to it.
    var deletedElsewhere = false
    /// The server refused a write. PadPad stops sending until the person saves again.
    var refused = false
    /// What the pad says while `refused`, which depends on why Marfa didn't take the write.
    var refusal = PadMarfaProblem.refused.message
    /// A conflict moved PadPad's text to a copy the server made, which this copy hasn't read yet.
    var awaitingCopy = false
    /// Items the pad left for a copy a conflict made. Writes queued for them are still answered, and a later
    /// conflict on one moves the pad to the newer copy.
    var earlier: Set<String> = []
    /// The writes whose answers the pad acted on. An answer can be heard from the copy's changes, a drain's report
    /// and the queue, and is acted on once.
    var handled: Set<String> = []
    /// Every write the pad queued.
    var writes: Set<String> = []
    /// The pad's writes Marfa didn't take while the pad shows their text. They leave the queue once the pad's text is
    /// elsewhere: sent again, in a file, or cleared by the person.
    var failed: Set<String> = []
    /// The pad's writes the server holds until the person signs in again.
    var waitingForSignIn: Set<String> = []
    /// Marfa turned off while the pad was kept in this item. When Marfa turns on again the pad goes on in it, on the
    /// version it typed on, or starts a new item if the item is gone.
    var rejoining = false
    /// The type the item was created with. Changing the setting affects new pads only.
    let type: String

    init(type: String, tier: Tier) {
        self.type = type
        self.tier = tier
    }

    /// The item is gone, so the pad's next send creates a new one with all of its text.
    func startOver() {
        itemID = nil
        typedOn = 0
        earlier = []
        awaitingCopy = false
        rejoining = false
    }
}

// Keeping quick-pad drafts in Marfa. Every write lands in the working copy's queue at once, so typing, closing,
// clearing and quitting never wait on the network.
extension PadDocument {
    /// Whether this draft is kept in Marfa: a quick-pad draft with no file, in Markdown or plain text, with a
    /// destination chosen and a sign-in kept. RTF stays on this Mac. After Marfa turns Off it is kept until it has
    /// queued its text.
    var keepsInMarfa: Bool {
        (choosesMarfa || (isLeavingMarfa && canKeepInMarfa)) && marfa?.isSignedIn == true
    }

    /// Whether the person chose to keep this draft in Marfa, signed in or not, so Marfa's problems concern it.
    var choosesMarfa: Bool {
        canKeepInMarfa && marfa?.settings.destination != .off
    }

    /// Whether this draft can be kept in Marfa at all: a quick-pad draft with no file, not in RTF.
    private var canKeepInMarfa: Bool {
        marfa != nil && isQuickPad && url == nil && currentFormat != .rtf
    }

    /// The item's title: the pad's name if renamed, otherwise its first line without Markdown heading marks.
    var marfaTitle: String {
        if let pendingName, !pendingName.isEmpty { return String(pendingName.prefix(Self.marfaTitleLimit)) }
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let title = currentFormat == .md
            ? line.replacing(/^#{1,6}[ \t]+/, with: "").trimmingCharacters(in: .whitespaces)
            : line
        return String(title.prefix(Self.marfaTitleLimit))
    }

    private static var marfaTitleLimit: Int { 120 }

    /// Sends the text after a pause in typing. Called for every change to `text` and the name. Nothing PadPad does
    /// while it quits sends, since the pad may show text the person just discarded.
    func scheduleMarfaSend() {
        guard keepsInMarfa, workspace?.isQuitting != true else { return }
        marfaPause.restart { [weak self] in self?.queueMarfaSend() }
    }

    /// Queues the text now, after any send before it. `tier` moves the item there. Nil when there is nothing to
    /// send: the pad isn't kept in Marfa, or it has no item and no text.
    @discardableResult
    func queueMarfaSend(tier: Tier? = nil) -> Task<Bool, Never>? {
        marfaPause.cancel()
        guard keepsInMarfa, let marfa else { return nil }
        let snapshot = PadMarfaText(title: marfaTitle, body: text)
        let link: PadMarfaLink
        if let marfaLink {
            link = marfaLink
        } else {
            guard !snapshot.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let destination = marfa.settings.destination.tier else { return nil }
            link = PadMarfaLink(type: marfa.settings.type, tier: tier ?? destination)
            marfaLink = link
        }
        marfaSendsInFlight += 1
        return enqueueMarfa { document in
            defer { document.marfaSendsInFlight -= 1 }
            return await document.send(snapshot, on: link, tier: tier, through: marfa)
        }
    }

    /// The one answer to whether the pad's text is safe. A linked pad's title and text are safe only when a write of
    /// its own that is still in the queue, unsettled and may still reach Marfa, carries exactly them, or Marfa took
    /// such a write: accepted, merged, or conflicted with a copy that holds them. Text the pad took from the copy, as
    /// another device's change, is safe too. It reads the copy's queue and answers through the library, never what the
    /// pad remembers sending or whether it looks unsaved. Writes in `excluding` don't count while unanswered, so a
    /// caller can ask whether the text stays safe without them. A pad with no item is safe only while it is empty.
    func marfaHoldsText(excluding: Set<String> = []) -> Bool {
        guard let link = marfaLink, let id = link.itemID else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingName == nil
        }
        guard !link.deletedElsewhere, let marfa, let fields = link.fields else { return false }
        let safe = marfa.latest(on: id, among: link.writes, excluding: excluding, fields: fields)
        return safe == PadMarfaText(title: marfaTitle, body: text)
    }

    /// The settle guard's part for the quick pad: of the writes about to be let go, those that hold the only copy of
    /// its text. While the pad's text stays safe without them, none; otherwise every one of them that carries the pad's
    /// text or title as they are now, whatever Marfa answered and whichever item it was for, so the last write carrying
    /// them stays until another write carrying them is queued or taken. Moving to a copy a conflict made changes
    /// nothing here.
    func marfaWritesHoldingOnlyCopy(among settling: Set<String>) -> Set<String> {
        guard keepsInMarfa, let link = marfaLink, let marfa, let fields = link.fields else { return [] }
        let mine = settling.intersection(link.writes)
        guard !mine.isEmpty, !marfaHoldsText(excluding: settling) else { return [] }
        return mine.filter { write in
            guard let carried = marfa.carried(by: write, fields: fields) else { return false }
            return carried.body == text || carried.title == marfaTitle
        }
    }

    /// What keeps Marfa from taking a pad that chooses it, such as a left-out scope or a set-aside copy. It shows while the
    /// server answers.
    var marfaWideMessage: PadMessage? { choosesMarfa ? marfa?.problem?.message : nil }

    /// What the pad says after a change that clears other messages: its own stop in sending to Marfa, else what keeps
    /// Marfa from taking any pad.
    var marfaStandingMessage: PadMessage? {
        guard keepsInMarfa, let link = marfaLink else { return marfaWideMessage }
        if link.deletedElsewhere { return Self.deletedElsewhere }
        return link.refused ? link.refusal : marfaWideMessage
    }

    /// Whether the quick pad, kept in Marfa, may clear after its time away without letting go of text: its text is
    /// safe, as `marfaHoldsText()` says, and no send is on its way.
    var marfaLetsClear: Bool {
        marfaSendsInFlight == 0 && marfaHoldsText()
    }

    /// Queues what isn't safe yet and waits until the copy holds it. False when the text still isn't safe.
    func flushToMarfa() async -> Bool {
        if keepsInMarfa, !marfaHoldsText() { queueMarfaSend() }
        _ = await marfaSending?.value
        return !keepsInMarfa || marfaHoldsText()
    }

    /// Reads the pad's item again: adopts its version when the text is PadPad's, reloads a pad with no unsent
    /// text when another device changed it, and notices a delete.
    @discardableResult
    func reconcileWithMarfa() -> Task<Bool, Never>? {
        guard keepsInMarfa, let marfa, let link = marfaLink, link.itemID != nil else { return nil }
        return enqueueMarfa { document in await document.reconcile(link, through: marfa) }
    }

    /// Follows a change the library tells. The library hands answers to `marfaAnswered(_:)`.
    func marfaChanged(_ change: Change) {
        guard let id = marfaLink?.itemID else { return }
        switch change.origin {
        case .server where change.itemId == id:
            reconcileWithMarfa()
        case .refreshed(.hydrated), .refreshed(.caughtUp), .refreshed(.unfinished):
            reconcileWithMarfa()
        default:
            break
        }
    }

    /// Acts on answers the library heard, then reads the item again, since the pad may now follow a copy a conflict
    /// made, or may have nothing left unanswered. Returns the writes the copy can forget.
    func marfaAnswered(_ answers: [PadMarfaAnswer]) -> [String] {
        let settled = settleMarfaAnswers(answers)
        if settled.acted { reconcileWithMarfa() }
        return settled.forget
    }

    /// The one place the pad acts on the server's answers, wherever they were heard. Each answer is acted on once: a
    /// conflict that kept the pad's text in a copy moves the pad there. A write Marfa didn't take is acted on at once,
    /// before the pad reads its item again, and the library shows its text again or keeps it for the pad.
    ///
    /// Returns whether it acted on any answer to the pad's writes, and the writes the copy can forget: every settled
    /// answer Marfa took, except while the pad's first text is being created, when an answer may be for an item the
    /// pad doesn't know yet.
    private func settleMarfaAnswers(_ answers: [PadMarfaAnswer]) -> (acted: Bool, forget: [String]) {
        var acted = false
        var forget: [String] = []
        for answer in answers {
            if let link = marfaLink, link.writes.contains(answer.id) {
                if case .blocked(.credentialRefused, _)? = answer.verdict {
                    link.waitingForSignIn.insert(answer.id)
                } else if answer.verdict != nil {
                    link.waitingForSignIn.remove(answer.id)
                }
            }
            if let failure = marfa?.failure(of: answer.verdict) {
                let recovery = PadMarfaRecovery(id: answer.id, writes: [answer.id], itemID: answer.itemID,
                                                createFailed: answer.kind == .createItem, failure: failure,
                                                title: nil, body: nil)
                if takeMarfaFailure(recovery) == false { acted = true }
                continue
            }
            guard answer.isSettled else { continue }
            guard let link = marfaLink else {
                forget.append(answer.id)
                continue
            }
            guard let id = link.itemID else { continue }
            if let item = answer.itemID, item == id || link.earlier.contains(item) {
                if link.handled.insert(answer.id).inserted {
                    act(on: answer, about: item, for: link, on: id)
                    acted = true
                }
            }
            forget.append(answer.id)
        }
        return (acted, forget)
    }

    private func act(on answer: PadMarfaAnswer, about item: String, for link: PadMarfaLink, on id: String) {
        switch answer.verdict {
        case .conflicted(let copyID?, _, _)?:
            // The server kept the other device's text and put this pad's in a copy, which the pad follows.
            link.earlier.insert(id)
            link.earlier.insert(item)
            link.earlier.remove(copyID)
            link.itemID = copyID
            link.typedOn = 0
            link.awaitingCopy = true
            if keepsInMarfa { error = Self.keptBoth }
        default:
            break
        }
    }

    /// Takes writes Marfa didn't take, if they are the pad's. Nil when they aren't, or when the pad can't show their
    /// text, so the library shows it in a draft of its own. True when the pad's text stays safe without the writes, as
    /// `marfaHoldsText(excluding:)` says, so they can go and the pad goes on as it is. Otherwise false: on the pad's
    /// item it stops sending and says so, until the person saves again; the pad keeps the writes while it shows their
    /// text; and after a failure on an item it left, it sends all of its text where it is now.
    ///
    /// While Marfa is off the pad is a local draft, which clears as one, so the text opens in a draft of its own, and
    /// the pad sends all of its text when Marfa turns on again.
    func takeMarfaFailure(_ recovery: PadMarfaRecovery) -> Bool? {
        if !keepsInMarfa, let link = marfaLink, link.rejoining, !link.writes.isDisjoint(with: recovery.writes) {
            link.handled.formUnion(recovery.writes)
            if recovery.itemID == link.itemID, recovery.createFailed { link.startOver() }
            return nil
        }
        guard let link = marfaLink, !link.writes.isDisjoint(with: recovery.writes), keepsInMarfa else { return nil }
        let fresh = recovery.writes.subtracting(link.handled)
        link.handled.formUnion(fresh)
        // Writes that carry nothing the pad still needs cost nothing, so the pad goes on as it is.
        if marfaHoldsText(excluding: recovery.writes) {
            link.failed.subtract(recovery.writes)
            return true
        }
        let onItem = recovery.itemID == nil || recovery.itemID == link.itemID
        if !fresh.isEmpty, onItem {
            // Said again on a pad already refused, since a send during a read may have marked it saved.
            stopSending(link, after: recovery.createFailed ? .createItem : .updateItem)
            notice = nil
            link.refusal = recovery.failure.padMessage
            error = link.refusal
        }
        link.failed.formUnion(recovery.writes)
        if !fresh.isEmpty, !onItem { scheduleMarfaSend() }
        return false
    }

    /// Reads the copy's queue and acts on any answer the pad hasn't acted on yet. True while a write to the pad's item,
    /// or to an item it left, is unanswered or blocked, or the queue can't be read. A write that never goes to the
    /// server, and whose text the pad showed, changes the item no more, so it doesn't count.
    private func settleQueue(of link: PadMarfaLink, in copy: WorkingCopy, through marfa: PadMarfaLibrary) async -> Bool {
        guard let writes = try? await marfa.queuedWrites(in: copy) else { return true }
        let answers = writes.map(PadMarfaAnswer.init)
        marfa.forget(settleMarfaAnswers(answers).forget, in: copy)
        guard link === marfaLink, let id = link.itemID else { return true }
        let items = link.earlier.union([id])
        let stuck = marfa.stuck(writes)
        return answers.contains { !$0.isSettled && !stuck.contains($0.id) && $0.itemID.map(items.contains) == true }
    }

    /// The draft became a file: it keeps its text there and sends nothing more to Marfa.
    func stopKeepingInMarfa() {
        marfaPause.cancel()
        let link = marfaLink
        // The pad lets go of its writes first, so the settle guard no longer keeps them for it.
        marfaLink = nil
        if let link { marfa?.settle(link.writes, because: .savedAsFile) }
    }

    /// The pad drops its item: it cleared after its time away, or the person started a new one or emptied it with
    /// Discard. Writes Marfa didn't take go with it, since a pad holding any clears only by the person's choice, unless
    /// a recovered draft shows their text only in memory; writes still on their way are shown again if Marfa doesn't
    /// take them.
    func dropMarfaLink() {
        marfaPause.cancel()
        let link = marfaLink
        // The pad lets go of its writes first, so the settle guard no longer keeps them for it.
        marfaLink = nil
        if let link { marfa?.settle(link.failed, because: .discarded) }
    }

    /// A draft emptied without a decision to keep anything starts over: no item, no name, no notice, and no message
    /// beyond what keeps Marfa from taking a pad that chooses it.
    func startOverWithoutItem() {
        pendingName = nil
        notice = nil
        dropMarfaLink()
        error = marfaWideMessage
    }

    /// Pads stopped being kept in Marfa, by a sign-out or the destination turning Off: a pad that was kept there stays
    /// as a local draft, unsaved, so it can be saved as a file and clears only as a draft does. Writes still on their
    /// way are shown again if Marfa doesn't take them.
    ///
    /// At Off the pad first queues what isn't safe yet, typed just before, and the copy closes only after the task this
    /// returns. A sign-out removes the copy once the person agreed to lose its unsent writes, so writes Marfa didn't take
    /// go with it, and the pad drops its item. While the copy stays, they stay in it until a look through it shows their
    /// text in a draft of its own, and the pad keeps them and doesn't clear until then. A pad with an item keeps it too,
    /// and goes on in it if Marfa turns on again before the draft clears. A pad with no item, or whose item was deleted
    /// in Marfa, has none to go on in.
    func becomeLocalDraft(keepingItem: Bool) -> Task<Bool, Never>? {
        guard keepingItem else {
            marfaPause.cancel()
            if marfaLink != nil {
                savedText = ""
                marfaLink = nil
            }
            return nil
        }
        let stopped = marfaLink.map { $0.refused || $0.deletedElsewhere } ?? false
        if canKeepInMarfa, marfa?.isSignedIn == true, !stopped, !marfaHoldsText() {
            isLeavingMarfa = true
            queueMarfaSend()
            return enqueueMarfa { document in
                document.isLeavingMarfa = false
                document.leaveMarfa()
                return true
            }
        }
        leaveMarfa()
        return nil
    }

    /// The pad becomes a local draft once Marfa is off, keeping its item, if it has one, to go on in when Marfa turns on
    /// again. With no item it lets go of the link, unless the link holds writes Marfa didn't take.
    private func leaveMarfa() {
        marfaPause.cancel()
        guard let link = marfaLink else { return }
        savedText = ""
        if link.itemID != nil, !link.deletedElsewhere {
            link.rejoining = true
        } else if link.failed.isEmpty {
            marfaLink = nil
        }
    }

    /// A draft on disk holds the text of these writes now, so the pad stops keeping them and no longer says Marfa
    /// didn't take them. With Marfa on it goes on in the same item and sends all of its text; while Marfa is off it
    /// clears as a draft does, and sends all of its text if Marfa turns on again.
    func marfaTextShownElsewhere(_ writes: Set<String>) {
        guard let link = marfaLink, !link.failed.isDisjoint(with: writes) else { return }
        link.failed.subtract(writes)
        guard link.failed.isEmpty else { return }
        link.refused = false
        if error == PadMarfaProblem.refused.message || error == PadMarfaProblem.needsUpdate.message { error = nil }
        if keepsInMarfa {
            scheduleMarfaSend()
        } else if !link.rejoining {
            marfaLink = nil
        }
    }

    /// Shows a draft opened with text Marfa didn't take, as it is kept on disk. `onDisk` says whether a file holds it.
    func showRecoveredDraft(_ draft: PadRecoveredDraft, onDisk: Bool) {
        let format = PadFormat(rawValue: draft.format).flatMap { $0 == .rtf ? nil : $0 } ?? .md
        replaceDraft(format: format, text: draft.text)
        savedText = ""
        pendingName = Self.shownName(of: draft)
        error = .recoveredDraft(reason: draft.reason, kept: true)
        recoveredDraft = draft
        recoveredDraftOnDisk = onDisk
    }

    /// The person saved a draft PadPad opened with text Marfa didn't take as a file, or discarded it, so its kept copy
    /// goes, and its writes leave the queue even if the copy never reached the disk. Nothing else deletes it.
    func forgetRecoveredDraft(because reason: PadMarfaRelease) {
        guard let draft = recoveredDraft else { return }
        // The window stops holding the writes first, so they can leave the queue.
        recoveredDraft = nil
        recoveredDraftOnDisk = false
        workspace?.recoveredDrafts.remove(draft.id)
        workspace?.marfa.settle(Set(draft.writes), because: reason)
        // The quick pad kept its own writes only while no draft on disk held their text.
        workspace?.quickPad.marfaTextShownElsewhere(Set(draft.writes))
    }

    /// A draft opened with text Marfa didn't take stays on disk through a quit, with the text it shows now, and opens
    /// again at launch. When it can't be written, quitting asks whenever that would lose what it shows. True when
    /// quitting loses nothing the person didn't let go; nil when this isn't such a draft.
    func keepRecoveredDraftThroughQuit() -> Bool? {
        guard let draft = recoveredDraft, let drafts = workspace?.recoveredDrafts else { return nil }
        let current = recoveredDraftShown(over: draft)
        if (try? drafts.keep(current)) != nil {
            recoveredDraft = current
            recoveredDraftOnDisk = true
            return true
        }
        guard let question = recoveredDraftQuitQuestion else { return true }
        switch resolveUnsavedChanges?() ?? confirmQuit(question) {
        case .save where question != .discardDraft:
            saveCurrent()
            return !isDirty
        case .save, .cancel:
            return false
        case .discard where question == .saveEdits:
            // Only the edits go: the draft stays on disk as it is, with its name.
            text = draft.text
            pendingName = Self.shownName(of: draft)
            reloadEditor()
            return true
        case .discard:
            // The window shows none of the discarded text, in case a later window cancels the quit.
            forgetRecoveredDraft(because: .discarded)
            text = savedText
            pendingName = nil
            error = nil
            reloadEditor()
            return true
        }
    }

    /// What quitting asks when the draft can't be written now. Nil when the file on disk holds all it shows.
    var recoveredDraftQuitQuestion: PadRecoveredDraftQuestion? {
        guard let draft = recoveredDraft else { return nil }
        if recoveredDraftOnDisk { return recoveredDraftShown(over: draft) == draft ? nil : .saveEdits }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .discardDraft : .saveDraft
    }

    /// The draft holding what the window shows: its edits and name, or the draft as it was when the person emptied it.
    private func recoveredDraftShown(over draft: PadRecoveredDraft) -> PadRecoveredDraft {
        let blank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let unchanged = text == draft.text && pendingName == Self.shownName(of: draft)
        return blank || unchanged ? draft : draft.editing(text, title: pendingName)
    }

    /// The name a recovered draft's window shows for its title, or nil when the title is its text or not a name.
    private static func shownName(of draft: PadRecoveredDraft) -> String? {
        guard let title = draft.title, !title.isEmpty, draft.text != title else { return nil }
        return try? PadFilename.validatedStem(title)
    }

    /// Saves to Marfa: Feed moves the item to the library, Library sends now. Both confirm.
    func saveToMarfa() async {
        guard !isBusy, keepsInMarfa else { return }
        operation = .transition
        defer { operation = nil }
        guard await captureLatestEditor() else { return }
        // Saving a pad deleted elsewhere keeps it as a new item. Saving a pad Marfa didn't take sends all of it again.
        // The writes it replaces leave the queue only once the write that carries all of the text is queued, so a
        // failed save leaves the text in the queue as well as in the window.
        var replaced = Set<String>()
        var refusedLink: PadMarfaLink?
        if let link = marfaLink, link.deletedElsewhere {
            replaced = link.writes
            marfaLink = nil
            savedText = ""
        }
        if let link = marfaLink, link.refused {
            link.refused = false
            refusedLink = link
        }
        guard let sending = queueMarfaSend(tier: .library), await sending.value else {
            if let refusedLink, refusedLink === marfaLink { refusedLink.refused = true }
            return
        }
        // The send let go of the writes Marfa didn't take, as far as the settle guard allows.
        if !replaced.isEmpty { marfa?.settle(replaced, because: .sentAgain) }
        await marfa?.recoveriesFinished()
        // Marfa may have refused a write while the save waited, which the pad now says instead, and the pad says it saved
        // only once its text is safe.
        guard marfaLink?.refused != true, marfaHoldsText() else { return }
        error = nil
        notice = "Saved to Marfa"
    }

    /// A write Marfa didn't take left the server without the pad's text, so the pad is unsaved again and the next save
    /// sends all of it. A failed create made no item, so the next save creates one.
    private func stopSending(_ link: PadMarfaLink, after kind: WriteKind) {
        link.refused = true
        if kind == .createItem { link.itemID = nil }
        if link === marfaLink, keepsInMarfa { savedText = "" }
    }

    private func enqueueMarfa(_ step: @escaping @MainActor @Sendable (PadDocument) async -> Bool) -> Task<Bool, Never> {
        let previous = marfaSending
        let task = Task { [weak self] () -> Bool in
            _ = await previous?.value
            guard let self else { return false }
            return await step(self)
        }
        marfaSending = task
        return task
    }

    private func send(_ snapshot: PadMarfaText, on link: PadMarfaLink, tier: Tier?,
                      through marfa: PadMarfaLibrary) async -> Bool {
        guard !link.refused, !link.deletedElsewhere, let copy = await marfa.workingCopy() else { return false }
        let fields = await marfa.fields(for: link.type)
        // While the copy opened, the pad may have become a file, cleared or signed out.
        guard link === marfaLink, keepsInMarfa, await rejoin(link, in: copy, through: marfa) else { return false }
        link.fields = fields
        do {
            if let id = link.itemID {
                guard try await update(id, to: snapshot, on: link, tier: tier, fields: fields, in: copy, through: marfa)
                else { return false }
            } else {
                var properties = marfa.settings.properties
                properties[fields.body] = .string(snapshot.body)
                if !snapshot.title.isEmpty { properties[fields.title] = .string(snapshot.title) }
                let itemTier = tier ?? link.tier
                let write = try await marfa.queue(.create(Draft(type: link.type, properties: properties,
                                                                tags: marfa.settings.createTags, tier: itemTier)),
                                                  in: copy)
                link.writes.insert(write.id)
                link.itemID = write.itemId
                link.typedOn = 0
                link.tier = itemTier
                // A drain may answer the create before the pad knew its item, so the pad reads the queue once it does.
                _ = enqueueMarfa { document in
                    if link === document.marfaLink { _ = await document.settleQueue(of: link, in: copy, through: marfa) }
                    return true
                }
            }
            marfa.drainSoon()
            // A write Marfa didn't take, heard during a read, left the pad refused: it stays unsaved until Save.
            guard !link.refused else { return true }
            // The queue carries the pad's text again, so writes Marfa didn't take can go, as far as the guard allows.
            if !link.failed.isEmpty { link.failed.subtract(marfa.settle(link.failed, because: .sentAgain)) }
            if link === marfaLink, keepsInMarfa { savedText = snapshot.body }
            return true
        } catch {
            if link === marfaLink, keepsInMarfa { reportMarfa(error, hydrated: marfa.hasHydrated) }
            return false
        }
    }

    /// After Marfa was off, goes on in the pad's item, or starts a new one if the item is gone. False when the pad
    /// moved on during the read.
    private func rejoin(_ link: PadMarfaLink, in copy: WorkingCopy, through marfa: PadMarfaLibrary) async -> Bool {
        guard link.rejoining, let id = link.itemID else { return true }
        let row: Item?
        do {
            row = try await marfa.item(id, in: copy)
        } catch {
            // The copy can't say yet; the send reads the item again.
            return isCurrent(link, on: id)
        }
        guard isCurrent(link, on: id) else { return false }
        if row == nil, !link.awaitingCopy { link.startOver() } else { link.rejoining = false }
        return true
    }

    /// Sends what changed since the last send. False when the item is gone or the copy hasn't read it yet.
    private func update(_ id: String, to snapshot: PadMarfaText, on link: PadMarfaLink, tier: Tier?,
                        fields: (title: String, body: String), in copy: WorkingCopy,
                        through marfa: PadMarfaLibrary) async throws -> Bool {
        let held: Int64?
        do {
            let row = try await marfa.item(id, in: copy)
            guard isCurrent(link, on: id) else { return false }
            guard let row else {
                if !link.awaitingCopy { markDeletedElsewhere(link) }
                return false
            }
            let queued = (try? await marfa.queuedWrites(in: copy)) ?? []
            guard isCurrent(link, on: id) else { return false }
            let stuck = marfa.stuck(queued)
            let ownWritesPending = queued.contains {
                link.writes.contains($0.id) && $0.itemId == id && !PadMarfaAnswer($0).isSettled && !stuck.contains($0.id)
            }
            adopt(row, into: link, ownWritesPending: ownWritesPending)
            held = row.version
        } catch MarfaError.hydrationIncomplete {
            guard isCurrent(link, on: id) else { return false }
            held = nil
        }
        // An edit carries each field that isn't safe yet, as the queue and Marfa's answers say.
        let safe = marfa.safeFields(on: id, among: link.writes, fields: fields)
        var edit = Edit(baseVersion: link.typedOn)
        if snapshot.body != safe.body { edit.properties[fields.body] = .string(snapshot.body) }
        if snapshot.title != safe.title {
            if snapshot.title.isEmpty { edit.clearProperties.insert(fields.title) }
            else { edit.properties[fields.title] = .string(snapshot.title) }
        }
        if let tier, tier != link.tier { edit.tier = tier }
        guard !edit.properties.members.isEmpty || !edit.clearProperties.isEmpty || edit.tier != nil else { return true }
        let write: QueuedWrite
        if held == link.typedOn {
            write = try await marfa.queue(.update(id, edit), in: copy)
        } else if let held {
            // Text typed on version 0 was read behind this copy's own create, which the server answered with 1.
            if link.typedOn == 0, held > 0 { edit.baseVersion = 1 }
            write = try await marfa.queue(.updateAsRead(id, edit), in: copy)
        } else {
            do {
                write = try await marfa.queue(.update(id, edit), in: copy)
            } catch MarfaError.invalid {
                write = try await marfa.queue(.updateAsRead(id, edit), in: copy)
            }
        }
        link.writes.insert(write.id)
        if let moved = edit.tier { link.tier = moved }
        return true
    }

    /// Whether `link` is still the pad's and still on `id`. An answer during a read can move the pad to a copy a
    /// conflict made, and the pad can become a file, clear or sign out.
    private func isCurrent(_ link: PadMarfaLink, on id: String) -> Bool {
        link === marfaLink && keepsInMarfa && link.itemID == id
    }

    /// While the item holds the title and text that are safe for it, nobody else changed it, so the pad's text is on
    /// the held version. Once another device changed either, the pad's edits go as read on the version it typed on, so
    /// the server merges them. While the pad's own writes are unanswered the held row shows their text over whatever
    /// the server took since, so it says nothing about what the pad read. A copy made by a conflict holds the text the
    /// server put in it, and the pad sends what isn't safe there: on the version the copy holds while that is still the
    /// text the server put in it, or as read on the copy's first version once another device changed it.
    private func adopt(_ row: Item, into link: PadMarfaLink, ownWritesPending: Bool) {
        guard let id = link.itemID, row.id == id else { return }
        if link.awaitingCopy {
            link.awaitingCopy = false
            if let fields = link.fields, marfa?.latest(on: id, among: link.writes, fields: fields) == PadMarfaText(row) {
                link.typedOn = row.version
            }
            if link === marfaLink, keepsInMarfa { savedText = row.body ?? "" }
        } else if !ownWritesPending, let fields = link.fields,
                  marfa?.latest(on: id, among: link.writes, fields: fields) == PadMarfaText(row) {
            link.typedOn = row.version
        }
        if let tier = row.tier { link.tier = tier }
    }

    /// The pad decides from the queue as it is now, never from which notice arrived first: it acts on answers it hasn't
    /// yet, which can move it to a copy a conflict made, and reloads another device's text only while none of its own
    /// writes is unanswered.
    private func reconcile(_ link: PadMarfaLink, through marfa: PadMarfaLibrary) async -> Bool {
        guard !link.deletedElsewhere, let copy = await marfa.workingCopy() else { return true }
        let ownWritesPending = await settleQueue(of: link, in: copy, through: marfa)
        guard link === marfaLink, keepsInMarfa, let id = link.itemID, !link.deletedElsewhere else { return true }
        let row: Item?
        do {
            row = try await marfa.item(id, in: copy)
        } catch {
            return true
        }
        guard isCurrent(link, on: id) else { return true }
        guard let row else {
            if link.rejoining, !link.awaitingCopy {
                // The item went while Marfa was off, so the pad's text starts a new one.
                link.startOver()
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { marfaLink = nil } else { queueMarfaSend() }
            } else if !link.awaitingCopy {
                markDeletedElsewhere(link)
            }
            return true
        }
        link.rejoining = false
        let wasAwaiting = link.awaitingCopy
        adopt(row, into: link, ownWritesPending: ownWritesPending)
        if wasAwaiting {
            // Text typed before the copy read Marfa's copy goes now, if Marfa's copy doesn't hold it.
            if !marfaHoldsText() { scheduleMarfaSend() }
            return true
        }
        // Another device changed the title or the text. Only a pad whose text is safe takes it; a pad with text that
        // isn't safe yet sends it as read on the version it showed.
        guard !ownWritesPending, let fields = link.fields,
              marfa.latest(on: id, among: link.writes, fields: fields) != PadMarfaText(row),
              marfaHoldsText(), !isBusy else { return true }
        if isVisible {
            operation = .transition
            let captured = await captureLatestEditor()
            operation = nil
            guard captured, isCurrent(link, on: id), marfaHoldsText() else { return true }
        }
        let body = row.body ?? ""
        let title = row.title ?? ""
        text = body
        savedText = body
        // A title that isn't the text's first line is the pad's name.
        pendingName = nil
        if !title.isEmpty, title != marfaTitle, let name = try? PadFilename.validatedStem(title) { pendingName = name }
        marfa.hold(PadMarfaText(title: marfaTitle, body: body), on: id)
        link.typedOn = row.version
        marfaPause.cancel()
        reloadEditor()
        return true
    }

    private func markDeletedElsewhere(_ link: PadMarfaLink) {
        link.deletedElsewhere = true
        guard link === marfaLink, keepsInMarfa else { return }
        // The text is no longer in Marfa, so it is unsaved until Save sends it as a new item.
        savedText = ""
        error = Self.deletedElsewhere
    }

    private func reportMarfa(_ error: any Error, hydrated: Bool) {
        if let error = error as? MarfaError {
            switch error {
            // The copy can't take a pad of a type it hasn't read yet; the pad sends again once it has.
            case .hydrationIncomplete: return
            case .unknownType where !hydrated: return
            default: break
            }
        }
        guard let problem = PadMarfaProblem(error) else { return }
        notice = nil
        self.error = problem.message
    }

    static let deletedElsewhere = PadMessage(text: "This pad was deleted in Marfa.", hint: "To keep it, save it again.")
    static let keptBoth = PadMessage(text: "This pad changed on another device.",
                                     hint: "Marfa kept both versions. Your text is in a copy.")
}
