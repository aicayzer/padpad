import AppKit
import KeyboardShortcuts
import Marfa
import Observation

/// Owns the quick pad and independent document lifetimes; menus never guess a document from a filename.
@MainActor
@Observable
final class PadWorkspace {
    let quickPad: PadDocument
    let settings: AppSettings
    /// Where quick-pad drafts are kept when the person chooses Marfa.
    let marfa: PadMarfaLibrary
    /// Folders the person let PadPad read, for images and linked notes. Shared by every document.
    let folderAccess: PadFolderAccess
    /// The files the quick pad saved, for History.
    let recentPads: PadRecentPads
    /// The drafts opened with text Marfa didn't take, kept until the person saves or discards each.
    let recoveredDrafts: PadRecoveredDrafts
    private(set) var documents: [PadDocument] = []
    private var focusedDocument: PadDocument
    private let defaults: UserDefaults
    private let presentsWindows: Bool
    private(set) var isTransitioning = false
    /// PadPad agreed to quit, so nothing new opens.
    private(set) var isTerminating = false
    /// PadPad is asking each window whether it may quit.
    private(set) var isQuitting = false
    private(set) var resetError: String?
    /// Why signing out of Marfa from Settings didn't finish.
    private(set) var marfaError: String?
    private let presentAlert: PadAlert.Presenter?
    private let selectSaveFile: (@MainActor (URL, String) async -> URL?)?
    @ObservationIgnored private var allNotesWindow: PadAllNotesWindow?
    /// Which open pad each Marfa note is linked to.
    @ObservationIgnored let noteLinks = PadNoteLinks()

    init(settings: AppSettings, defaults: UserDefaults = .standard, presentsWindows: Bool = true,
         defaultFolder: URL? = nil, noticeDuration: Duration = .seconds(2),
         presentAlert: PadAlert.Presenter? = nil, marfa: PadMarfaLibrary? = nil,
         recoveredDrafts: PadRecoveredDrafts? = nil,
         copyPath: (@MainActor (String) -> Void)? = nil,
         selectSaveFile: (@MainActor (URL, String) async -> URL?)? = nil) {
        self.settings = settings
        self.defaults = defaults
        self.presentsWindows = presentsWindows
        self.presentAlert = presentAlert
        self.selectSaveFile = selectSaveFile
        folderAccess = PadFolderAccess(defaults: defaults)
        recentPads = PadRecentPads(defaults: defaults)
        self.recoveredDrafts = recoveredDrafts ?? PadRecoveredDrafts()
        let pad = if let copyPath {
            PadDocument(defaults: defaults, defaultFolder: defaultFolder, presentsWindow: presentsWindows,
                        noticeDuration: noticeDuration, copyPath: copyPath, selectSaveFile: selectSaveFile,
                        presentAlert: presentAlert)
        } else {
            PadDocument(defaults: defaults, defaultFolder: defaultFolder, presentsWindow: presentsWindows,
                        noticeDuration: noticeDuration, selectSaveFile: selectSaveFile, presentAlert: presentAlert)
        }
        quickPad = pad
        focusedDocument = pad
        let marfa = marfa ?? PadMarfaLibrary(settings: PadMarfaSettings(defaults: defaults))
        self.marfa = marfa
        pad.appSettings = settings
        pad.workspace = self
        pad.marfa = marfa
        // Every pad kept in Marfa hears the library: the quick pad and each note opened from All Notes.
        marfa.onChange = { [weak self] change in
            for document in self?.marfaDocuments ?? [] { document.marfaChanged(change) }
            self?.allNotesWindow?.refresh()
        }
        marfa.onAnswers = { [weak self] answers in
            guard let self else { return [] }
            for document in marfaDocuments { document.marfaAnswered(answers) }
            return marfaForgets(answers)
        }
        marfa.onProblem = { [weak self] problem in
            for document in self?.marfaDocuments ?? [] where document.choosesMarfa {
                document.notice = nil
                document.error = problem.message
            }
        }
        marfa.onOpen = { [weak self] in
            for document in self?.marfaDocuments ?? [] { document.scheduleMarfaSend() }
        }
        marfa.onHydrate = { [weak self] in
            for document in self?.marfaDocuments ?? [] {
                document.scheduleMarfaSend()
                document.reconcileWithMarfa()
            }
        }
        marfa.onLocalDraft = { [weak self] keepsCopy in
            let leaving = (self?.marfaDocuments ?? []).compactMap { $0.becomeLocalDraft(keepingItem: keepsCopy) }
            guard !leaving.isEmpty else { return nil }
            return Task {
                for task in leaving { _ = await task.value }
                return true
            }
        }
        marfa.onFailure = { [weak self] in self?.recover($0) }
        marfa.onTrashFailure = { [weak self] failure in self?.presentForTrash(.trashFailure(failure), in: nil) { _ in } }
        marfa.onTrashChanged = { [weak self] in
            for document in self?.marfaDocuments ?? [] where document.marfaLink?.deletedElsewhere == true {
                document.reconcileWithMarfa()
            }
        }
        marfa.onlyCopies = { [weak self] settling in
            guard let self else { return [] }
            let drafts = documents.filter { $0.recoveredDraft != nil }
            let unkept = drafts.filter { !$0.recoveredDraftOnDisk }.flatMap { $0.recoveredDraft?.writes ?? [] }
            // A draft on disk holds the text of its writes, so none of them is the only copy of a pad's text.
            let onDisk = drafts.filter(\.recoveredDraftOnDisk).flatMap { $0.recoveredDraft?.writes ?? [] }
            let padsOnly = marfaDocuments.reduce(into: Set<String>()) {
                $0.formUnion($1.marfaWritesHoldingOnlyCopy(among: settling))
            }
            return settling.intersection(unkept).union(padsOnly.subtracting(onDisk))
        }
        marfa.settings.onDraftsChange = { [weak pad] in pad?.scheduleMarfaSend() }
    }

    /// The pads the library's changes and answers reach: the quick pad and every note window.
    var marfaDocuments: [PadDocument] { [quickPad] + documents.filter { $0.marfa != nil } }

    /// The answered writes the copy can forget: a write leaves the queue only once no pad needs it any more, wherever
    /// the answer was heard.
    func marfaForgets(_ answers: [PadMarfaAnswer]) -> [String] {
        let pads = marfaDocuments
        return answers.filter { answer in pads.allSatisfy { $0.marfaLetsForget(answer) } }.map(\.id)
    }

    /// A pad text Marfa didn't take is shown elsewhere now, so each pad stops keeping those writes.
    func marfaTextShownElsewhere(_ writes: Set<String>) {
        for document in marfaDocuments { document.marfaTextShownElsewhere(writes) }
    }

    /// Shows again the text of writes Marfa didn't take, and says why the writes may now leave the queue. Text that is
    /// still the quick pad's stays there: `sentAgain` once the pad sends all of it again, nil while the pad shows the
    /// writes as not taken. Any other text opens in a draft window of its own, never over the quick pad's text, saying
    /// why, and is kept on disk until the person saves it as a file or discards it (`keptOnDisk` once every write's
    /// text is in a draft on disk). A crash before then leaves the writes, and the next look shows the same drafts,
    /// never a second window for the same writes. Nil while PadPad quits or resets, so it is shown at a later look or
    /// the next launch, and while a draft can't be kept on disk: it still opens and says so, its writes stay in the
    /// queue, and the quick pad keeps them, until a later look keeps it or the person decides.
    func recover(_ recovery: PadMarfaRecovery) -> PadMarfaRelease? {
        guard !isTransitioning, !isTerminating else { return nil }
        // A window already showing some of the writes keeps what it shows, since the person may be editing it. It is
        // kept on disk before the quick pad answers, since the quick pad holds its own copy of that text only until a
        // draft on disk does.
        let windows = documents.filter { window in
            window.recoveredDraft.map { !recovery.writes.isDisjoint(with: $0.writes) } ?? false
        }
        let shown = Set(windows.flatMap { $0.recoveredDraft?.writes ?? [] })
        var kept = windows.reduce(true) { kept, window in
            (window.recoveredDraft.map { keep($0, shownIn: window) } ?? true) && kept
        }
        if kept, !shown.isEmpty { marfaTextShownElsewhere(shown) }
        if recovery.writes.isSubset(of: shown) { return kept ? .keptOnDisk : nil }
        for document in marfaDocuments {
            if let taken = document.takeMarfaFailure(recovery) { return taken ? .sentAgain : nil }
        }
        let body = recovery.body ?? ""
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? recovery.title ?? "" : body
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            marfaTextShownElsewhere(recovery.writes)
            return .sentAgain
        }
        // The writes no window shows open in a draft of their own, which holds all of the text.
        let extra = recovery.writes.subtracting(shown)
        if let id = extra.contains(recovery.id) ? recovery.id : extra.sorted().first {
            let format = quickPad.drafts.format == .rtf ? PadFormat.md : quickPad.drafts.format
            let draft = PadRecoveredDraft(id: id, writes: extra.sorted(), title: recovery.title, text: text,
                                          format: format.rawValue, reason: recovery.failure.reason, date: .now)
            kept = keep(draft, shownIn: open(draft)) && kept
        }
        guard kept else { return nil }
        marfaTextShownElsewhere(recovery.writes)
        return .keptOnDisk
    }

    /// Writes the draft a window shows to disk, and says in the window whether it could. A failure is always said;
    /// success replaces only what the draft said before.
    private func keep(_ draft: PadRecoveredDraft, shownIn window: PadDocument) -> Bool {
        let kept = (try? recoveredDrafts.keep(draft)) != nil
        if kept { window.recoveredDraftOnDisk = true }
        let message = PadMessage.recoveredDraft(reason: draft.reason, kept: kept)
        if window.error != message, !kept || window.error?.text == message.text { window.error = message }
        return kept
    }

    /// Opens again every draft kept with text Marfa didn't take, as when it first opened. The app calls it once at
    /// launch, before the library starts.
    func restoreRecoveredDrafts() {
        for draft in recoveredDrafts.all() where !documents.contains(where: { $0.recoveredDraft?.id == draft.id }) {
            open(draft, onDisk: true)
        }
    }

    @discardableResult
    private func open(_ draft: PadRecoveredDraft, onDisk: Bool = false) -> PadDocument {
        let document = PadDocument(defaults: defaults, defaultFolder: quickPad.folder,
                                   presentsWindow: presentsWindows, role: .file, drafts: quickPad.drafts,
                                   editingShortcuts: quickPad.editingShortcuts, presentAlert: presentAlert)
        document.appSettings = settings
        document.workspace = self
        document.showRecoveredDraft(draft, onDisk: onDisk)
        documents.append(document)
        settings.hasFileWindows = true
        focusedDocument = document
        document.show()
        return document
    }

    /// Opens a note from History or All Notes in its own window, which saves back to it. The window shows the note as
    /// the copy holds it now, never as a list showed it. A note has at most one open pad, so the pad linked to it comes
    /// forward instead. Only while Save to is Marfa.
    func openNote(_ id: String) async {
        guard canOpenNotes else { return }
        if let linked = noteLinks.pad(linkedTo: id) {
            linked.showCurrent()
            return
        }
        // Writes another pad or a recovered draft holds once the copy is read stay theirs.
        let others = { [self] in
            allDocuments.reduce(into: Set<String>()) { held, document in
                held.formUnion(document.marfaLink?.writes ?? [])
                held.formUnion(document.recoveredDraft?.writes ?? [])
            }
        }
        guard let found = await marfa.open(note: id, sparing: others), canOpenNotes else { return }
        let opening: PadMarfaOpening
        switch found {
        case .note(let found):
            opening = found
        case .withdrawing:
            showNoteNotReady(.noteBeingWithdrawn)
            return
        case .changeNotTaken:
            showNoteNotReady(.noteChangeInDraft)
            return
        }
        // A pad may have linked to the note while the copy was read.
        if let linked = noteLinks.pad(linkedTo: id) {
            linked.showCurrent()
            return
        }
        let document = PadDocument(defaults: defaults, defaultFolder: quickPad.folder,
                                   presentsWindow: presentsWindows, role: .file, drafts: quickPad.drafts,
                                   editingShortcuts: quickPad.editingShortcuts, selectSaveFile: selectSaveFile,
                                   presentAlert: presentAlert)
        document.appSettings = settings
        document.workspace = self
        document.marfa = marfa
        document.showMarfaNote(opening)
        documents.append(document)
        // The window links to its note once it is one of the workspace's pads.
        noteLinks.update(document)
        settings.hasFileWindows = true
        focusedDocument = document
        document.show()
    }

    private var canOpenNotes: Bool { marfa.settings.isOn && !isTransitioning && !isTerminating }

    private func showNoteNotReady(_ alert: PadAlert) {
        present(alert, in: nil) { _ in }
    }

    private func present(_ alert: PadAlert, in window: NSWindow?, then completion: @escaping @MainActor (Bool) -> Void) {
        let present = presentAlert ?? (presentsWindows ? PadAlert.presentSystem : nil)
        present?(alert, window, completion)
    }

    /// Shows an alert about the Trash on `window` while it is on screen, else as a sheet on the quick pad, which it
    /// shows: History hides the quick pad when its shortcut menu takes focus, and an app-modal alert can open out of
    /// sight.
    private func presentForTrash(_ alert: PadAlert, in window: NSWindow?,
                                 then completion: @escaping @MainActor (Bool) -> Void) {
        guard presentsWindows, window?.isVisible != true else {
            present(alert, in: window, then: completion)
            return
        }
        quickPad.showCurrent()
        present(alert, in: quickPad.panel?.isVisible == true ? quickPad.panel : nil, then: completion)
    }

    /// The open pad showing `note`: the quick pad or a window kept in it. A pad that left the note for a copy a conflict
    /// made shows another item.
    func pad(showing note: String) -> PadDocument? {
        allDocuments.first { $0.marfaLink?.itemID == note || $0.marfaNoteID == note }
    }

    /// Asks before moving a note from All Notes or History to the Trash, naming it, and says what happens to text an
    /// open pad shows that Marfa doesn't hold yet. What it says holds when the person confirms: a pad it says keeps
    /// its text keeps it, even if a send finished while the alert was open. Only while Save to is Marfa.
    func confirmMoveToTrash(_ note: String, name: String, in window: NSWindow?) {
        guard canOpenNotes else { return }
        Task {
            let pad = pad(showing: note)
            if let pad, !pad.isBusy { _ = await pad.captureLatestEditor() }
            let keeps = pad.flatMap { $0.leavesForTrashCleanly ? nil : $0.role }
            presentForTrash(.moveToTrash(name: name, keepsUnsaved: keeps), in: window) { [weak self] confirmed in
                guard confirmed else { return }
                Task { await self?.moveToTrash(note, name: name, in: window, keepingOpen: keeps != nil ? pad : nil) }
            }
        }
    }

    /// Moves a note to the Trash through the queue. An open pad that shows only what Marfa holds closes, or the quick
    /// pad starts a new draft, since Restore brings the note back whole. A pad showing text Marfa doesn't hold keeps it,
    /// unsaved, and says the note is in the Trash; Save keeps it as a new note. So does `keepingOpen`, the pad the
    /// confirmation said keeps its text. Returns whether the move was queued.
    @discardableResult
    func moveToTrash(_ note: String, name: String, in window: NSWindow? = nil,
                     keepingOpen kept: PadDocument? = nil) async -> Bool {
        guard canOpenNotes else { return false }
        let marfa = marfa
        let move: @MainActor @Sendable () async throws -> Void = { try await marfa.moveToTrash(note, name: name) }
        do {
            if let pad = pad(showing: note) {
                if !pad.isBusy { _ = await pad.captureLatestEditor() }
                if pad !== kept, pad.leavesForTrashCleanly, pad.isQuickPad {
                    pad.resetDocument()
                } else if pad !== kept, pad.leavesForTrashCleanly {
                    await pad.closeFileWindow()
                }
            }
            // A window still open, such as one that was busy, keeps its text.
            if let pad = pad(showing: note) { try await pad.keepTextThroughTrash(while: move) } else { try await move() }
            allNotesWindow?.refresh()
            return true
        } catch {
            let reason = (error as? PadTrashProblem == .signedOut ? PadMarfaProblem.signedOut : .unavailable).message.sentences
            presentForTrash(PadAlert(title: "“\(name)” wasn’t moved to the Trash", message: reason), in: window) { _ in }
            return false
        }
    }

    /// Shows All Notes, the list of every note in Marfa. Only while Save to is Marfa.
    func showAllNotes() {
        guard marfa.settings.isOn, !isTransitioning, !isTerminating, presentsWindows else { return }
        if let allNotesWindow {
            allNotesWindow.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let window = PadAllNotesWindow(library: marfa, open: { [weak self] note in
            Task { await self?.openNote(note.id) }
        }, trash: { [weak self] note, window in
            self?.confirmMoveToTrash(note.id, name: Self.noteName(note), in: window)
        }, onClose: { [weak self] in self?.allNotesWindow = nil })
        allNotesWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    var activeDocument: PadDocument { focusedDocument }
    var canUseFileSize: Bool { documents.contains { $0.windowSize != nil } }
    var fileForSettings: PadDocument? {
        documents.first(where: { $0 === focusedDocument }) ?? documents.last
    }
    var allDocuments: [PadDocument] { [quickPad] + documents }

    func didFocus(_ document: PadDocument) {
        focusedDocument = document
        document.recordDiagnostic(.focus)
    }

    func open(_ file: URL) {
        guard !isTransitioning else { return }
        let scope = file.startAccessingSecurityScopedResource()
        defer { if scope { file.stopAccessingSecurityScopedResource() } }
        if let existing = document(at: file) {
            existing.showCurrent()
            return
        }
        let document = PadDocument(defaults: defaults, defaultFolder: quickPad.folder,
                                   presentsWindow: presentsWindows, role: .file, drafts: quickPad.drafts,
                                   editingShortcuts: quickPad.editingShortcuts, presentAlert: presentAlert)
        document.appSettings = settings
        document.workspace = self
        documents.append(document)
        // Activate before presenting the first file; minimization does not remove this membership.
        settings.hasFileWindows = true
        // A file that fails to open reports its own alert and never gets a window.
        if !document.openDocument(file) {
            documents.removeAll { $0 === document }
            settings.hasFileWindows = !documents.isEmpty
        } else {
            focusedDocument = document
        }
    }

    func document(at url: URL, excluding excluded: PadDocument? = nil) -> PadDocument? {
        allDocuments.first { candidate in
            guard candidate !== excluded, let existing = candidate.url else { return false }
            if existing.resolvingSymlinksInPath().standardizedFileURL == url.resolvingSymlinksInPath().standardizedFileURL {
                return true
            }
            // Hard links also identify the same file, while equal names in different folders do not.
            guard let lhs = try? FileManager.default.attributesOfItem(atPath: existing.path),
                  let rhs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let leftInode = lhs[.systemFileNumber] as? NSNumber,
                  let rightInode = rhs[.systemFileNumber] as? NSNumber,
                  let leftDevice = lhs[.systemNumber] as? NSNumber,
                  let rightDevice = rhs[.systemNumber] as? NSNumber else { return false }
            return leftInode == rightInode && leftDevice == rightDevice
        }
    }

    /// After a folder grant, shows the images and links it makes readable in every document inside that folder,
    /// and in the document that asked.
    func referencesBecameReadable(in folder: URL, for requester: PadDocument) {
        for document in allDocuments {
            let inside = document.referenceFolder.map { PadFolderAccess.contains(folder, $0) } ?? false
            if document === requester || inside { document.markdownEditor?.refreshReferences() }
        }
    }

    func didClose(_ document: PadDocument) {
        documents.removeAll { $0 === document }
        noteLinks.remove(document)
        if focusedDocument === document { focusedDocument = documents.last ?? quickPad }
        settings.hasFileWindows = !documents.isEmpty
    }

    func reopen() {
        if let file = fileForSettings { file.showCurrent() }
        else { quickPad.showCurrent() }
    }

    func useCurrentQuickPadSize() {
        guard let size = quickPad.windowSize else { return }
        settings.quickPadWidth = size.width
        settings.quickPadHeight = size.height
    }

    func useCurrentFileSize() {
        guard let size = fileForSettings?.windowSize else { return }
        settings.fileWindowWidth = size.width
        settings.fileWindowHeight = size.height
    }

    func prepareToTerminate() async -> Bool {
        guard !isTransitioning else { return false }
        isTransitioning = true
        isQuitting = true
        defer {
            isTransitioning = false
            isQuitting = false
            // A canceled quit sends what each pad shows now, if a discarded draft held its text until then.
            if !isTerminating {
                for document in marfaDocuments where !document.marfaHoldsText() { document.scheduleMarfaSend() }
            }
            marfa.recoverSoon()
        }
        // Capture every editor before allowing a destructive decision in any window.
        for document in allDocuments {
            guard await document.captureForReset() else { return false }
        }
        // Only the copy's own queue is waited on, never the server.
        for document in marfaDocuments { _ = await document.flushToMarfa() }
        // A draft kept on this Mac while Save to is Marfa asks first, and Save sends it to Marfa.
        if await quickPad.decideMarfaDraft() == false { return false }
        for document in allDocuments {
            guard document.canTerminate() else { return false }
        }
        isTerminating = true
        return true
    }

    /// Signs out of Marfa from Settings. Each editor is captured first, so the pads that stop being kept in Marfa
    /// keep what they show; unsent writes are counted and confirmed before they go. Save to returns to This Mac.
    func signOutOfMarfa() async {
        guard !isTransitioning else { return }
        isTransitioning = true
        marfaError = nil
        defer {
            isTransitioning = false
            marfa.recoverSoon()
        }
        for document in allDocuments {
            guard await document.captureForReset() else {
                marfaError = "Couldn’t sign out of Marfa. Try again."
                return
            }
        }
        if case .failed = await marfa.signOut(confirming: { [quickPad] pads in
            await quickPad.confirm(.signOutUnsent(pads: pads))
        }) {
            marfaError = "Couldn’t sign out of Marfa. Try again."
        }
    }

    func resetApp() async {
        guard !isTransitioning else { return }
        isTransitioning = true
        defer { isTransitioning = false }
        resetError = nil
        defer { marfa.recoverSoon() }
        for document in allDocuments {
            guard await document.captureForReset() else {
                resetError = "Couldn’t reset PadPad. Try again."
                return
            }
        }
        // Signing out removes the copy and its unsent changes, so the person decides first. Canceling stops the reset.
        switch await marfa.reset(confirming: { [quickPad] pads in await quickPad.confirm(.signOutUnsent(pads: pads)) }) {
        case .signedOut: break
        case .kept: return
        case .failed:
            resetError = "Couldn’t sign out of Marfa. Try again."
            return
        }
        let login = LoginItemSettings()
        if login.enabled {
            await login.setEnabled(false)
            if let error = login.error { resetError = error; return }
        }
        KeyboardShortcuts.reset(.pad)
        folderAccess.reset()
        recentPads.reset()
        quickPad.resetQuickPadPreferences()
        settings.resetPreferences(from: NSApp.keyWindow)
        if let error = settings.activationPolicyError { resetError = error }
    }

    func screenConfigurationChanged() {
        for document in allDocuments { document.constrainWindowToScreens() }
    }
}

/// Which open pad each Marfa note is linked to. A note has at most one open pad: opening a note that a pad is linked to
/// brings that pad forward, and a pad never follows a conflict into a note another pad is linked to. Two pads in one
/// item would each send their whole text over the other's.
@MainActor
final class PadNoteLinks {
    private struct Holder {
        weak var pad: PadDocument?
    }

    private var holders: [String: Holder] = [:]

    /// The open pad linked to `note`.
    func pad(linkedTo note: String) -> PadDocument? {
        holders[note]?.pad
    }

    /// Whether `pad` may link to `note`: no other open pad is linked to it.
    func mayLink(_ pad: PadDocument, to note: String) -> Bool {
        self.pad(linkedTo: note).map { $0 === pad } ?? true
    }

    /// Records the notes `pad` is linked to now. A note another pad is linked to stays that pad's.
    func update(_ pad: PadDocument) {
        let notes = pad.linkedMarfaNotes
        holders = holders.filter { note, holder in
            guard let held = holder.pad else { return false }
            return held !== pad || notes.contains(note)
        }
        for note in notes where holders[note]?.pad == nil { holders[note] = Holder(pad: pad) }
    }

    /// The pad closed, so the notes it was linked to are free.
    func remove(_ pad: PadDocument) {
        holders = holders.filter { _, holder in holder.pad.map { $0 !== pad } ?? false }
    }
}
