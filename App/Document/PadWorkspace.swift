import AppKit
import KeyboardShortcuts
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
    private let presentAlert: PadAlert.Presenter?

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
        marfa.onChange = { [weak pad] in pad?.marfaChanged($0) }
        marfa.onAnswers = { [weak pad] in pad?.marfaAnswered($0) ?? [] }
        marfa.onProblem = { [weak pad] problem in
            guard let pad, pad.choosesMarfa else { return }
            pad.notice = nil
            pad.error = problem.message
        }
        marfa.onOpen = { [weak pad] in pad?.scheduleMarfaSend() }
        marfa.onHydrate = { [weak pad] in
            pad?.scheduleMarfaSend()
            pad?.reconcileWithMarfa()
        }
        marfa.onLocalDraft = { [weak pad] keepsCopy in pad?.becomeLocalDraft(keepingItem: keepsCopy) }
        marfa.onFailure = { [weak self] in self?.recover($0) }
        marfa.onlyCopies = { [weak self] settling in
            guard let self else { return [] }
            let drafts = documents.filter { $0.recoveredDraft != nil }
            let unkept = drafts.filter { !$0.recoveredDraftOnDisk }.flatMap { $0.recoveredDraft?.writes ?? [] }
            // A draft on disk holds the text of its writes, so none of them is the only copy of the quick pad's text.
            let onDisk = drafts.filter(\.recoveredDraftOnDisk).flatMap { $0.recoveredDraft?.writes ?? [] }
            let padOnly = quickPad.marfaWritesHoldingOnlyCopy(among: settling).subtracting(onDisk)
            return settling.intersection(unkept).union(padOnly)
        }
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
        if kept, !shown.isEmpty { quickPad.marfaTextShownElsewhere(shown) }
        if recovery.writes.isSubset(of: shown) { return kept ? .keptOnDisk : nil }
        if let taken = quickPad.takeMarfaFailure(recovery) { return taken ? .sentAgain : nil }
        let body = recovery.body ?? ""
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? recovery.title ?? "" : body
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            quickPad.marfaTextShownElsewhere(recovery.writes)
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
        quickPad.marfaTextShownElsewhere(recovery.writes)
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
            // A canceled quit sends what the quick pad shows now, if a discarded draft held its text until then.
            if !isTerminating, !quickPad.marfaHoldsText() { quickPad.scheduleMarfaSend() }
            marfa.recoverSoon()
        }
        // Capture every editor before allowing a destructive decision in any window.
        for document in allDocuments {
            guard await document.captureForReset() else { return false }
        }
        // Only the copy's own queue is waited on, never the server.
        _ = await quickPad.flushToMarfa()
        for document in allDocuments {
            guard document.canTerminate() else { return false }
        }
        isTerminating = true
        return true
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
