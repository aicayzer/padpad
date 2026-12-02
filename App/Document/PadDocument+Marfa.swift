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

/// The item a quick-pad draft or a note window is kept in, and the writes the pad queued for it. What is safe is read
/// from those writes in the copy's queue and Marfa's answers, never from here.
@MainActor
final class PadMarfaLink {
    /// Nil until the first text is queued.
    var itemID: String? {
        didSet { if itemID != oldValue { onRelink?() } }
    }
    /// The item's version the pad's text was typed on. Edits on any other version are sent as read on this one,
    /// so the server merges them.
    var typedOn: Int64 = 0
    /// The fields the item's type keeps its title and text in, known once the pad first sends.
    var fields: (title: String, body: String)?
    var tier: Tier
    /// The item left the copy, by a delete elsewhere or a move to the Trash. PadPad stops sending to it.
    var deletedElsewhere = false
    /// The person moved the item to the Trash from PadPad while the pad showed text Marfa didn't hold yet.
    var trashedHere = false
    /// The server refused a write. PadPad stops sending until the person saves again.
    var refused = false
    /// What the pad says while `refused`, which depends on why Marfa didn't take the write.
    var refusal = PadMarfaProblem.refused.message
    /// A conflict moved PadPad's text to a copy the server made, which this copy hasn't read yet.
    var awaitingCopy = false
    /// A conflict moved the pad's text to a new item while the pad wasn't kept in Marfa, so it says Marfa kept both
    /// when it next sends.
    var tellsKeptBoth = false
    /// Items the pad left for a copy a conflict made. Writes queued for them are still answered, and a later
    /// conflict on one moves the pad to the newer copy.
    var earlier: Set<String> = [] {
        didSet { if earlier != oldValue { onRelink?() } }
    }
    /// Called whenever the item or the items the pad left change, so the workspace knows which notes the pad is
    /// linked to.
    var onRelink: (@MainActor () -> Void)?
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
    /// Where the item is created, with its type, tags and properties. Changing the settings affects new notes only.
    private(set) var target: PadMarfaTarget
    /// The item's title: the name pattern's, given when the link was made, or the item's own, whole, for a note opened
    /// from History or All Notes. Renaming the pad overrides it with `pendingName`.
    var title: String
    var type: String { target.type }

    init(target: PadMarfaTarget, title: String) {
        self.target = target
        self.title = title
        tier = target.tier
    }

    /// Marfa made no item, so the next send creates one at `target` instead.
    func retarget(_ target: PadMarfaTarget) {
        guard itemID == nil else { return }
        self.target = target
        tier = target.tier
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
    /// Whether this pad is kept in Marfa as it is typed: a quick-pad draft with no file, in Markdown or plain text,
    /// while Save to is Marfa and a sign-in is kept, once it has an item or Drafts keeps drafts in Marfa; or a note
    /// opened from All Notes. RTF stays on this Mac until Save converts it. After Save to turns to This Mac it is kept
    /// until it has queued its text.
    var keepsInMarfa: Bool {
        (choosesMarfa || (isLeavingMarfa && canKeepInMarfa)) && marfa?.isSignedIn == true
    }

    /// Whether the person chose to keep this pad in Marfa, signed in or not, so Marfa's problems concern it.
    var choosesMarfa: Bool {
        guard canKeepInMarfa, let settings = marfa?.settings, settings.isOn else { return false }
        return marfaLink != nil || marfaNoteID != nil || settings.draftTier != nil
    }

    /// Whether this pad can be kept in Marfa at all: the quick pad's draft or a note window, with no file, not in RTF.
    private var canKeepInMarfa: Bool {
        marfa != nil && url == nil && currentFormat != .rtf && (isQuickPad || marfaNoteID != nil)
    }

    /// Whether Save sends the quick pad's draft to Marfa: Save to is Marfa and the draft is no file. A draft that stays
    /// on this Mac as it is typed goes to Marfa only when the person saves it.
    var savesToMarfa: Bool {
        isQuickPad && url == nil && recoveredDraft == nil && marfa?.settings.isOn == true
    }

    /// The item's title: the pad's name if the person renamed it, otherwise the link's title. A title is never cut:
    /// Marfa gets it whole, and only what is shown is shortened.
    var marfaTitle: String {
        if let name = pendingName, !name.isEmpty, name != marfaLink?.title { return name }
        return marfaLink?.title ?? ""
    }

    private nonisolated static let shownTitleLimit = 120

    /// A title as a window, History or All Notes shows it: whole up to 120 characters, otherwise cut short with an
    /// ellipsis. Only for showing; Marfa always gets the whole title.
    nonisolated static func shownTitle(_ title: String) -> String {
        title.count > shownTitleLimit ? String(title.prefix(shownTitleLimit - 1)) + "…" : title
    }

    /// The notes this pad is linked to: the item it is kept in, the items it left for a copy a conflict made, and the
    /// note a window shows. Whether the pad is kept in Marfa right now plays no part, so a pad in rich text or waiting
    /// for Marfa to turn on again keeps its note.
    var linkedMarfaNotes: Set<String> {
        var notes = marfaLink?.earlier ?? []
        if let id = marfaLink?.itemID { notes.insert(id) }
        if let marfaNoteID { notes.insert(marfaNoteID) }
        return notes
    }

    /// Tells the workspace which notes the pad is linked to now. A pad that closed links to none again.
    func marfaNotesChanged() {
        guard let workspace, workspace.marfaDocuments.contains(where: { $0 === self }) else { return }
        workspace.noteLinks.update(self)
    }

    /// Starts keeping the pad in a new item at `target`, titled `title`, or by the pad's name or the name pattern's
    /// next title, whole.
    private func startMarfaLink(at target: PadMarfaTarget, title: String? = nil) -> PadMarfaLink {
        let title = title ?? pendingName ?? drafts.takeNoteTitle(now: currentDate())
        let link = PadMarfaLink(target: target, title: title)
        marfaLink = link
        return link
    }

    /// Sends the text after a pause in typing. Called for every change to `text` and the name. Nothing PadPad does
    /// while it quits sends, since the pad may show text the person just discarded.
    func scheduleMarfaSend() {
        guard keepsInMarfa, workspace?.isQuitting != true else { return }
        marfaPause.restart { [weak self] in self?.queueMarfaSend() }
    }

    /// Queues the text now, after any send before it. With `target`, a pad with no item creates one there, and a pad
    /// kept in an item moves it to the target's place; the type, tags and properties apply only to a new item. Without
    /// it, a new item goes where Drafts says. Nil when there is nothing to send: the pad isn't kept in Marfa, or it has
    /// no item and no text.
    @discardableResult
    func queueMarfaSend(to target: PadMarfaTarget? = nil) -> Task<Bool, Never>? {
        marfaPause.cancel()
        guard let marfa else { return nil }
        if marfaLink == nil {
            guard canKeepInMarfa, marfa.settings.isOn, marfa.isSignedIn, !isLeavingMarfa,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let start = target ?? marfa.settings.draftTarget else { return nil }
            _ = startMarfaLink(at: start)
        }
        guard keepsInMarfa, let link = marfaLink else { return nil }
        let snapshot = PadMarfaText(title: marfaTitle, body: text)
        let tier = target?.tier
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

    /// The settle guard's part for this pad: of the writes about to be let go, those that hold the only copy of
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
        if link.deletedElsewhere { return link.trashedHere ? Self.movedToTrash : Self.deletedElsewhere }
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
        // The row may have changed, also when a write left the queue and the row stopped showing its text. A pad with
        // nothing unsent takes the row as the copy holds it.
        case .refreshed(.hydrated), .refreshed(.caughtUp), .refreshed(.unfinished), .refreshed(.withdrawn),
             .refreshed(.forgotten):
            reconcileWithMarfa()
        default:
            break
        }
    }

    /// Acts on answers the library heard, then reads the item again, since the pad may now follow a copy a conflict
    /// made, or may have nothing left unanswered. Returns the writes this pad lets the copy forget; the workspace
    /// forgets only what every pad lets go.
    @discardableResult
    func marfaAnswered(_ answers: [PadMarfaAnswer]) -> [String] {
        if settleMarfaAnswers(answers) { reconcileWithMarfa() }
        return answers.filter(marfaLetsForget).map(\.id)
    }

    /// Whether this pad lets the copy forget the write `answer` answers: Marfa took it or it failed alone, and the pad
    /// acted on it if it was about the pad's item or an item the pad left. Never a failure, which the library shows
    /// again first. While the pad's first text is being created, no answer about another item either, since it may be
    /// for the item the pad doesn't know yet.
    func marfaLetsForget(_ answer: PadMarfaAnswer) -> Bool {
        guard marfa?.failure(of: answer.verdict) == nil, answer.isSettled else { return false }
        guard let link = marfaLink else { return true }
        if let item = answer.itemID, item == link.itemID || link.earlier.contains(item) {
            return link.handled.contains(answer.id)
        }
        return link.itemID != nil || marfaSendsInFlight == 0
    }

    /// The one place the pad acts on the server's answers, wherever they were heard. Each answer is acted on once: a
    /// conflict that kept the pad's text in a copy moves the pad there. A write Marfa didn't take is acted on at once,
    /// before the pad reads its item again, and the library shows its text again or keeps it for the pad. Returns
    /// whether it acted on any answer to the pad's writes.
    private func settleMarfaAnswers(_ answers: [PadMarfaAnswer]) -> Bool {
        var acted = false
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
            guard answer.isSettled, let link = marfaLink, let id = link.itemID else { continue }
            if let item = answer.itemID, item == id || link.earlier.contains(item), link.handled.insert(answer.id).inserted {
                act(on: answer, about: item, for: link, on: id)
                acted = true
            }
        }
        return acted
    }

    private func act(on answer: PadMarfaAnswer, about item: String, for link: PadMarfaLink, on id: String) {
        switch answer.verdict {
        case .conflicted(let copyID?, _, _)?:
            // The server kept the other device's text and put this pad's in a copy, which the pad follows.
            link.earlier.insert(id)
            link.earlier.insert(item)
            link.earlier.remove(copyID)
            if workspace?.noteLinks.mayLink(self, to: copyID) == false {
                // Another pad shows the copy, so this pad's text goes to a new item instead of over that pad's.
                link.itemID = nil
                link.typedOn = 0
                link.awaitingCopy = false
                guard keepsInMarfa else {
                    // The pad says so when it next sends, once it is kept in Marfa again.
                    link.tellsKeptBoth = true
                    return
                }
                error = Self.keptBoth
                savedText = ""
                scheduleMarfaSend()
                return
            }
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
        _ = settleMarfaAnswers(answers)
        await marfa.forgetNow(workspace?.marfaForgets(answers) ?? answers.filter(marfaLetsForget).map(\.id), in: copy)
        guard link === marfaLink, let id = link.itemID else { return true }
        let items = link.earlier.union([id])
        let stuck = marfa.stuck(writes)
        return answers.contains { !$0.isSettled && !stuck.contains($0.id) && $0.itemID.map(items.contains) == true }
    }

    /// The draft or note window became a file: it keeps its text there, sends nothing more to Marfa and lets go of its
    /// note.
    func stopKeepingInMarfa() {
        marfaPause.cancel()
        let link = marfaLink
        // The pad lets go of its writes first, so the settle guard no longer keeps them for it.
        marfaLink = nil
        marfaNoteID = nil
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

    /// Pads stopped being kept in Marfa, by a sign-out or Save to turning to This Mac: a pad that was kept there stays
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
            if let link = marfaLink {
                // The copy went with any move to the Trash Marfa hadn't taken, so the pad no longer says it moved.
                if link.trashedHere, error == Self.movedToTrash { error = nil }
                // What the pad typed after the conflict is in no copy, so it no longer says its text is in one.
                if error == Self.keptBoth { error = nil }
                savedText = ""
                marfaLink = nil
            }
            // A note window's text stays in the window, unsaved, so closing it asks.
            marfaNoteID = nil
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
        if error == Self.keptBoth { error = nil }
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
        if error?.text == PadMarfaProblem.refused.message.text || error == PadMarfaProblem.needsUpdate.message { error = nil }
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
        // Each pad kept its own writes only while no draft on disk held their text.
        workspace?.marfaTextShownElsewhere(Set(draft.writes))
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

    /// Saves to Marfa and confirms. The quick pad's draft goes where `target` says, which defaults to the Saved
    /// setting with the type, tags and properties of every new note: a new item is created there, and an item already
    /// kept elsewhere moves there. A note window stays where it is.
    func saveToMarfa(target: PadMarfaTarget? = nil) async {
        guard !isBusy else { return }
        operation = .transition
        defer { operation = nil }
        guard await captureLatestEditor() else { return }
        _ = await sendSave(target: target)
    }

    /// The save itself, for a caller that already holds the document. True once the pad's text is safe in Marfa.
    func sendSave(target: PadMarfaTarget? = nil) async -> Bool {
        guard let marfa else { return false }
        let target = isQuickPad ? target ?? marfa.settings.savedTarget : nil
        if !keepsInMarfa {
            // A quick pad in rich text keeps its item, so Save converts it and goes on there.
            guard savesToMarfa else { return false }
            guard marfa.isSignedIn else {
                notice = nil
                error = PadMarfaProblem.signedOut.message
                return false
            }
            // Marfa keeps Markdown, so a rich text draft converts first, as changing its format does.
            if currentFormat == .rtf {
                guard await convertForMarfa() else { return false }
            }
        }
        // Saving a pad deleted elsewhere keeps it as a new item. Saving a pad Marfa didn't take sends all of it again.
        // The writes it replaces leave the queue only once the write that carries all of the text is queued, so a
        // failed save leaves the text in the queue as well as in the window.
        var replaced = Set<String>()
        var refusedLink: PadMarfaLink?
        if let link = marfaLink, link.deletedElsewhere {
            replaced = link.writes
            marfaLink = nil
            savedText = ""
            if marfaNoteID != nil {
                // A note window's item is gone, so its text starts a new one where Saved says, keeping its title.
                _ = startMarfaLink(at: marfa.settings.savedTarget, title: link.title)
            } else if let target {
                _ = startMarfaLink(at: target, title: link.title)
            }
        }
        if let link = marfaLink, link.refused {
            link.refused = false
            refusedLink = link
            // Marfa made no item, so the save creates one from the settings as they are now, which the person may have
            // changed to mend the refusal. The link keeps its title and the writes Marfa didn't take.
            if link.itemID == nil { link.retarget(target ?? marfa.settings.savedTarget) }
        }
        guard let sending = queueMarfaSend(to: target), await sending.value else {
            if let refusedLink, refusedLink === marfaLink { refusedLink.refused = true }
            return false
        }
        if let id = marfaLink?.itemID, marfaNoteID != nil { marfaNoteID = id }
        // The send let go of the writes Marfa didn't take, as far as the settle guard allows.
        if !replaced.isEmpty { marfa.settle(replaced, because: .sentAgain) }
        await marfa.recoveriesFinished()
        // Marfa may have refused a write while the save waited, which the pad now says instead, and the pad says it saved
        // only once its text is safe.
        guard marfaLink?.refused != true, marfaHoldsText() else { return false }
        error = nil
        notice = "Saved to Marfa"
        return true
    }

    /// Converts a rich text draft to Markdown before it goes to Marfa, asking first when the conversion loses
    /// anything. False when the person canceled or it couldn't convert.
    private func convertForMarfa() async -> Bool {
        let id = documentID
        guard let conversion = await confirmedConversion(of: text, to: .md, savingCopy: false), documentID == id
        else { return false }
        replaceDraft(format: .md, text: conversion.text)
        reloadEditor()
        updateTitle()
        return true
    }

    /// Before New Draft or quitting: a draft that stays on this Mac while Save to is Marfa asks as any unsaved draft
    /// does, and Save sends it to Marfa where Saved says. True when the pad may go on; false when the person canceled
    /// or the save didn't keep the text. Nil when there is no such draft, so the usual decision applies.
    func decideMarfaDraft() async -> Bool? {
        guard savesToMarfa, marfa?.isSignedIn == true, !keepsInMarfa, marfaLink == nil, isDirty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch resolveUnsavedChanges?() ?? confirmUnsavedChanges() {
        case .cancel:
            return false
        case .save:
            return await sendSave()
        case .discard:
            text = savedText
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { startOverWithoutItem() }
            reloadEditor()
            return true
        }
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
        if link.tellsKeptBoth {
            link.tellsKeptBoth = false
            notice = nil
            error = Self.keptBoth
        }
        link.fields = fields
        do {
            if let id = link.itemID {
                guard try await update(id, to: snapshot, on: link, tier: tier, fields: fields, in: copy, through: marfa)
                else { return false }
            } else {
                let itemTier = tier ?? link.tier
                let draft = Self.marfaDraft(snapshot, at: link.target, tier: itemTier, fields: fields)
                let write = try await marfa.queue(.create(draft), in: copy)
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

    /// The item a pad's first text creates: the target's properties, then the title and the Markdown text, which win
    /// over a property of the same name, with the target's tags, in `tier`.
    static func marfaDraft(_ snapshot: PadMarfaText, at target: PadMarfaTarget, tier: Tier,
                           fields: (title: String, body: String)) -> Draft {
        var properties = target.properties
        properties[fields.body] = .string(snapshot.body)
        if !snapshot.title.isEmpty { properties[fields.title] = .string(snapshot.title) }
        return Draft(type: target.type, properties: properties, tags: target.tags, tier: tier)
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
        guard let copy = await marfa.workingCopy() else { return true }
        if link.deletedElsewhere, !(await noteCameBack(link, in: copy, through: marfa)) { return true }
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
        // The other device's title replaces the pad's.
        pendingName = nil
        link.title = title
        marfa.hold(PadMarfaText(title: marfaTitle, body: body), on: id)
        updateTitle()
        link.typedOn = row.version
        marfaPause.cancel()
        reloadEditor()
        return true
    }

    /// Whether moving this pad's note to the Trash costs nothing on screen: the window shows only what Marfa holds and
    /// nothing is on its way, so it can close, or the quick pad start a new draft, and Restore brings it all back.
    var leavesForTrashCleanly: Bool {
        guard !isBusy, marfaSendsInFlight == 0, let link = marfaLink, !link.refused, !link.deletedElsewhere,
              link.failed.isEmpty, recoveredDraft == nil else { return false }
        return keepsInMarfa && marfaHoldsText()
    }

    /// Before its note moves to the Trash, a pad showing text Marfa doesn't hold yet stops sending and keeps that
    /// text, unsaved, as when the note is deleted elsewhere: Save keeps it as a new note. It runs `move`, which queues
    /// the move, as a step of the pad's own sends, so a send already on its way finishes first and its write goes
    /// before the move, and a send that comes later finds the pad stopped. If `move` throws, the pad goes on as it was
    /// and the error is thrown again. If Marfa later lets the move go, or the note is restored, the pad goes on in the
    /// note once the copy holds it again (`noteCameBack`).
    func keepTextThroughTrash(while move: @escaping @MainActor @Sendable () async throws -> Void) async throws {
        marfaPause.cancel()
        let previous = marfaSending
        let step = Task { [weak self] () -> (any Error)? in
            _ = await previous?.value
            guard let self, let link = self.marfaLink else {
                do { try await move() } catch { return error }
                return nil
            }
            self.marfaPause.cancel()
            let wasDeleted = link.deletedElsewhere, wasTrashed = link.trashedHere
            let saved = self.savedText, shown = self.error
            link.deletedElsewhere = true
            link.trashedHere = true
            self.savedText = ""
            self.notice = nil
            self.error = Self.movedToTrash
            do {
                try await move()
                return nil
            } catch {
                link.deletedElsewhere = wasDeleted
                link.trashedHere = wasTrashed
                if link === self.marfaLink {
                    self.savedText = saved
                    self.error = shown
                    self.scheduleMarfaSend()
                }
                return error
            }
        }
        marfaSending = Task {
            _ = await step.value
            return true
        }
        if let error = await step.value { throw error }
    }

    /// The note a pad stopped sending to is back in the copy: Marfa didn't take the move to the Trash PadPad queued, or
    /// the note was restored. The pad leaves the deleted state, keeps its text, and goes on in the note as before, so a
    /// later send or Save updates the note. True when it went on.
    private func noteCameBack(_ link: PadMarfaLink, in copy: WorkingCopy, through marfa: PadMarfaLibrary) async -> Bool {
        guard link === marfaLink, keepsInMarfa, let id = link.itemID, !link.awaitingCopy else { return false }
        guard let row = try? await marfa.item(id, in: copy), row.state != .trashed,
              isCurrent(link, on: id), link.deletedElsewhere else { return false }
        link.deletedElsewhere = false
        link.trashedHere = false
        if error == Self.movedToTrash || error == Self.deletedElsewhere { error = marfaStandingMessage }
        if marfaHoldsText() { savedText = text } else { scheduleMarfaSend() }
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

    /// Shows a note from History or All Notes in this window, kept in its item, which the window saves back to through
    /// the same rules as the quick pad. Opening sends nothing: the window shows the note as the copy holds it, holds
    /// the writes `opening` names as its own, and counts the rest of the row as Marfa's.
    func showMarfaNote(_ opening: PadMarfaOpening) {
        let row = opening.row
        let target = PadMarfaTarget(tier: row.tier ?? .library, type: row.type, tags: row.tags, properties: [:])
        let link = PadMarfaLink(target: target, title: row.title ?? "")
        link.itemID = row.id
        link.typedOn = row.version
        link.fields = opening.fields
        link.writes = Set(opening.writes.map(\.id))
        link.waitingForSignIn = Set(opening.writes.filter { write in
            if case .blocked(.credentialRefused, _)? = write.verdict { return true }
            return false
        }.map(\.id))
        marfaNoteID = row.id
        marfaLink = link
        let body = row.body ?? ""
        replaceDraft(format: .md, text: body)
        marfaPause.cancel()
        marfa?.hold(opening.rowFields, on: row.id)
        // Text that isn't safe and that no write of the window's own carries shows as unsaved until the window sends it.
        savedText = opening.bodyUnsent ? "" : body
    }

    static let deletedElsewhere = PadMessage(text: "This pad was deleted in Marfa.", hint: "To keep it, save it again.")
    static let movedToTrash = PadMessage(text: "This note was moved to the Trash.", hint: "To keep it, save it again.")
    static let keptBoth = PadMessage(text: "This pad changed on another device.",
                                     hint: "Marfa kept both versions. Your text is in a copy.")
}
