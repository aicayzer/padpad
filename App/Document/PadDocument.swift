import AppKit
import Darwin
import InkKitRTF
import KeyboardShortcuts
import Marfa
import Observation
import UniformTypeIdentifiers

enum PadError: Error {
    case unsupported
    case encoding
    case changed
    case missingFolder
    case invalidName
    case emptyName
    /// A note's title, its name in Marfa, was left empty.
    case emptyTitle
    case nameTooLong
    case nameExists
    case renamePermission
}

enum PadUnsavedChangesDecision {
    case save, discard, cancel
}

/// What quitting asks about a draft PadPad opened with text Marfa didn't take, when the draft can't be written now.
enum PadRecoveredDraftQuestion {
    /// Its file holds the draft, not the edits: Save, Discard Changes (the file stays) or Cancel.
    case saveEdits
    /// No file holds the text it shows: Save, Discard (the text is deleted) or Cancel.
    case saveDraft
    /// No file holds the text, and the person emptied the window: Discard or Cancel.
    case discardDraft
}

/// One quick pad or file window's document. State lives here; the extensions in `PadDocument+*.swift`
/// add behavior by concern and update that state directly, so it is internal rather than private.
@MainActor
@Observable
final class PadDocument {
    enum Role { case quickPad, file }
    let diagnosticScope = UUID()
    let role: Role
    var isQuickPad: Bool { role == .quickPad }
    @ObservationIgnored weak var workspace: PadWorkspace?

    @ObservationIgnored var appSettings: AppSettings?
    let editingShortcuts: EditingShortcuts
    let onboarding: PadOnboarding
    var floating: Bool {
        didSet {
            defaults.set(floating, forKey: Self.floatingKey)
            panel?.level = isQuickPad && floating ? .floating : .normal
        }
    }

    /// Formats, saving, draft lifetime and naming, shared by every document in the workspace.
    let drafts: PadDraftSettings
    var hasFormatChoices: Bool { drafts.enabledFormats.count > 1 || !drafts.enabledFormats.contains(currentFormat) }
    var folder: URL
    var url: URL?
    var startsInReadingMode = false
    var pendingReadingDocumentID: UUID?
    var documentID = UUID()
    var text = "" {
        didSet {
            scheduleMarfaSend()
            guard currentFormat == .txt else { return }
            recordDiagnostic(.edit)
            if editorFeedback?.source == .edit { editorFeedback = nil }
        }
    }
    /// The last text written: to the file, or, for a draft kept in Marfa, to the working copy's queue. For a draft kept
    /// in Marfa it only shows whether the pad looks unsaved; `marfaHoldsText()` decides whether its text is safe.
    var savedText = ""
    /// Marfa turned Off and the pad is queuing its text before it becomes a local draft.
    @ObservationIgnored var isLeavingMarfa = false
    /// The library quick-pad drafts and notes are kept in. Nil for file windows.
    @ObservationIgnored var marfa: PadMarfaLibrary?
    /// The item this pad is kept in. Nil until the quick pad's first text is queued, and for a draft kept on this Mac.
    var marfaLink: PadMarfaLink? {
        didSet {
            guard marfaLink !== oldValue else { return }
            oldValue?.onRelink = nil
            marfaLink?.onRelink = { [weak self] in self?.marfaNotesChanged() }
            marfaNotesChanged()
        }
    }
    /// The note this window shows, opened from History or All Notes. Nil for the quick pad and every other window.
    var marfaNoteID: String? {
        didSet { if marfaNoteID != oldValue { marfaNotesChanged() } }
    }
    @ObservationIgnored var marfaPause: any PadTypingPause = PadTimedPause()
    /// The last send or read in the chain each Marfa step waits its turn in.
    @ObservationIgnored var marfaSending: Task<Bool, Never>?
    /// Sends queued in that chain that haven't finished. The pad doesn't clear while one is on its way.
    @ObservationIgnored var marfaSendsInFlight = 0
    /// For a draft opened with text Marfa didn't take, the draft as `PadRecoveredDrafts` keeps it on disk until the
    /// person saves it as a file or discards it.
    @ObservationIgnored var recoveredDraft: PadRecoveredDraft?
    /// Whether a file in `PadRecoveredDrafts` holds `recoveredDraft`. Until one does, the window holds the only copy of
    /// its text outside the queue, so its writes stay there.
    @ObservationIgnored var recoveredDraftOnDisk = false
    var isActive = false
    var settingsPresented = false
    var showSettings: @MainActor () -> Void = {}
    var renameRequest = 0
    /// A small problem shown in the panel. Problems that need a decision are alerts instead.
    var error: PadMessage? {
        didSet { if let error, error != oldValue { announceProblem(error) } }
    }
    /// The alert on screen. Its document is busy until the alert closes.
    private(set) var alert: PadAlert?
    var folderError: String?
    var editorFeedback: PadMarkdownEditorFeedback? {
        didSet { if let editorFeedback, editorFeedback != oldValue { announceProblem(editorFeedback.message) } }
    }
    var notice: String? {
        didSet {
            noticeRevealsFile = false
            noticeHeld = false
            scheduleNoticeExpiry()
        }
    }
    /// The notice is about the saved file, so clicking it shows the file in Finder.
    private(set) var noticeRevealsFile = false
    private var noticeHeld = false

    private func scheduleNoticeExpiry() {
        noticeTask?.cancel()
        noticeGeneration += 1
        guard notice != nil, !noticeHeld else { return }
        let generation = noticeGeneration
        let duration = noticeDuration
        noticeTask = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self, generation == self.noticeGeneration else { return }
            self.notice = nil
        }
    }

    /// Keeps the notice while the pointer is over it, so there is time to click it.
    func holdNotice(_ held: Bool) {
        guard notice != nil, held != noticeHeld else { return }
        noticeHeld = held
        scheduleNoticeExpiry()
    }

    func announceFile(_ text: String) {
        notice = text
        noticeRevealsFile = url != nil
    }
    private var noticeTask: Task<Void, Never>?
    private var noticeGeneration = 0
    private let noticeDuration: Duration
    var baseline: Data?
    var documentScope: URL?
    var folderScope: URL?
    var panel: (any PadDocumentWindow)?
    var dismissedAt: Date?
    /// The format of a draft that has no file. Assign it only through `replaceDraft`, so the stored text
    /// always matches its format: RTF text is JSON, and Markdown or plain text written over it would be lost.
    var scratchFormat: PadFormat
    var snapshotApplied = false
    var editorLoadedSource = ""
    var editorLoadedDocumentID: UUID?
    var markdownEditor: PadMarkdownEditorController?
    @ObservationIgnored var editorClipboard: (@MainActor () async throws -> PadClipboardContents)?
    @ObservationIgnored var editorSnapshot: (@MainActor () async throws -> String?)?
    /// Converts the loaded editor document between Markdown and RTF.
    @ObservationIgnored var editorConversion: (@MainActor (PadFormat) async throws -> PadConversion)?
    var pendingName: String?
    /// The clock for generated names. Tests set it.
    var currentDate: @MainActor () -> Date = { .now }
    enum Operation { case transition, filePanel, sharing }
    var operation: Operation?
    var sharePicker: NSSharingServicePicker?
    var shareDelegate: PadSharePickerDelegate?
    let defaults: UserDefaults
    let presentsWindow: Bool
    let copyPath: @MainActor (String) -> Void
    let selectOpenFile: (@MainActor () async -> URL?)?
    let selectSaveFolder: (@MainActor (URL) -> URL?)?
    let selectSaveFile: (@MainActor (URL, String) async -> URL?)?
    @ObservationIgnored var resolveUnsavedChanges: (@MainActor () -> PadUnsavedChangesDecision)?
    private let presentAlert: PadAlert.Presenter
    struct ReportedReadFailure: Equatable {
        let documentID: UUID
        let file: URL?
        let alert: PadAlert
        let bytes: Data?
    }
    // Returning focus after an alert must not repeat it for the same observed file contents.
    var reportedReadFailure: ReportedReadFailure?

    private static let floatingKey = "pad.floating"
    static let folderBookmarkKey = "pad.folderBookmark"

    static var downloadsFolder: URL {
        // FileManager points inside the sandbox. This path only suggests a location in the chooser.
        guard let record = getpwuid(getuid()), let home = String(validatingCString: record.pointee.pw_dir) else {
            return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        }
        return URL(fileURLWithPath: home, isDirectory: true).appending(path: "Downloads", directoryHint: .isDirectory)
    }

    init(defaults: UserDefaults = .standard,
         defaultFolder: URL? = nil, presentsWindow: Bool = true,
         role: Role = .quickPad, drafts: PadDraftSettings? = nil, editingShortcuts: EditingShortcuts? = nil,
         noticeDuration: Duration = .seconds(2),
         copyPath: @escaping @MainActor (String) -> Void = {
             NSPasteboard.general.clearContents()
             NSPasteboard.general.setString($0, forType: .string)
         },
         selectOpenFile: (@MainActor () async -> URL?)? = nil,
         selectSaveFile: (@MainActor (URL, String) async -> URL?)? = nil,
         selectSaveFolder: (@MainActor (URL) -> URL?)? = nil,
         resolveUnsavedChanges: (@MainActor () -> PadUnsavedChangesDecision)? = nil,
         presentAlert: PadAlert.Presenter? = nil) {
        self.role = role
        self.noticeDuration = noticeDuration
        self.defaults = defaults
        self.editingShortcuts = editingShortcuts ?? EditingShortcuts(defaults: defaults)
        onboarding = PadOnboarding(defaults: defaults)
        self.presentsWindow = presentsWindow
        self.copyPath = copyPath
        self.selectOpenFile = selectOpenFile
        self.selectSaveFile = selectSaveFile
        self.selectSaveFolder = selectSaveFolder
        self.resolveUnsavedChanges = resolveUnsavedChanges
        // A document without windows has nowhere to show an alert, so tests never see a modal.
        let headless: PadAlert.Presenter = { _, _, completion in completion(false) }
        self.presentAlert = presentAlert ?? (presentsWindow ? PadAlert.presentSystem : headless)
        #if DEBUG
        let defaultFloating = false
        #else
        let defaultFloating = true
        #endif
        floating = defaults.object(forKey: Self.floatingKey) == nil ? defaultFloating : defaults.bool(forKey: Self.floatingKey)
        let drafts = drafts ?? PadDraftSettings(defaults: defaults, correctsStoredFormats: role == .quickPad)
        self.drafts = drafts
        scratchFormat = drafts.format
        folder = defaultFolder ?? Self.downloadsFolder
        var stale = false
        if let data = defaults.data(forKey: Self.folderBookmarkKey),
           let resolved = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
            folder = resolved
            folderScope = resolved.startAccessingSecurityScopedResource() ? resolved : nil
            if stale, folderScope != nil,
               let refreshed = try? resolved.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                defaults.set(refreshed, forKey: Self.folderBookmarkKey)
            }
        }
    }

    var currentFormat: PadFormat { url.flatMap { PadFormat(rawValue: $0.pathExtension.lowercased()) } ?? scratchFormat }

    var isDirty: Bool { text != savedText }
    var canShare: Bool { !isBusy }
    var isBusy: Bool { operation != nil || alert != nil }
    var isVisible: Bool { panel?.isVisible == true }
    var needsFolderSelection: Bool { !hasSaveFolderAccess }

    var hasSaveFolderAccess: Bool {
        folderScope != nil || folder.resolvingSymlinksInPath().pathComponents
            .starts(with: FileManager.default.temporaryDirectory.resolvingSymlinksInPath().pathComponents)
    }
    /// The name to edit when renaming. An unnamed draft starts from the name Save would give it: a file's name, or the
    /// note's title in Marfa.
    var editableName: String {
        if let url { return url.deletingPathExtension().lastPathComponent }
        if let pendingName { return pendingName }
        if let link = marfaLink, keepsInMarfa || marfaNoteID != nil { return link.title }
        if savesToMarfa { return drafts.nextNoteTitle(now: currentDate()) }
        return drafts.nextName(in: folder, format: currentFormat, now: currentDate())
            .map { ($0 as NSString).deletingPathExtension } ?? ""
    }
    var displayName: String {
        if namesMarfaNote { return marfaTitle.isEmpty ? "Draft" : Self.shownTitle(marfaTitle) }
        return url?.lastPathComponent ?? fileStem.map { "\($0).\(currentFormat.rawValue)" } ?? "Draft"
    }
    /// What happens to an unsaved quick-pad draft, for its title. Nil once the document is a file.
    var draftStatus: String? {
        guard url == nil else { return nil }
        if keepsInMarfa, let marfa {
            if marfaLink?.refused == true { return "Marfa didn’t take this pad. Save sends it again." }
            if marfa.problem == .signedOut || marfaLink?.waitingForSignIn.isEmpty == false {
                return "Not sent. PadPad sends it when you sign in to Marfa again."
            }
            guard let tier = marfaLink?.tier ?? marfa.settings.draftTier else { return nil }
            let place = tier == .library ? PadMarfaPlace.library : .feed
            let saved = marfa.settings.saved
            guard isQuickPad, saved != place else { return "Kept in your Marfa \(place.title.lowercased())." }
            return "Kept in your Marfa \(place.title.lowercased()). Save moves it to your \(saved.title.lowercased())."
        }
        if isQuickPad, savesToMarfa {
            if marfa?.isSignedIn != true { return "Not saved. Sign in to Marfa to save it." }
            return "Not saved. Drafts clear \(drafts.clearingDescription)."
        }
        // Only the quick pad's drafts clear; a draft in its own window stays until it is saved or closed.
        guard isQuickPad else { return "Not saved." }
        if drafts.saveAutomatically { return "Not saved yet. PadPad saves it when you close it." }
        return "Not saved. Drafts clear \(drafts.clearingDescription)."
    }
    /// The file holds everything in the editor.
    var isSaved: Bool { url != nil && !isDirty }
    /// Save has something to do: write changes, create a file from a draft with text, confirm a saved file, or
    /// move or confirm a draft kept in Marfa.
    var canSave: Bool { !isBusy && (url != nil || isDirty || (keepsInMarfa && marfaLink != nil)) }
    /// The quick pad fills the screen, or a file window is zoomed. The header shows the matching button.
    var isExpanded = false
    var namePreview: String { drafts.namePreview(now: currentDate()) }

    /// Clicking the message pill clears the problem it shows: a document error first, then editor feedback.
    func dismissMessage() {
        if error != nil { error = nil } else { editorFeedback = nil }
        guard nativeWindow?.isKeyWindow == true, let editor = markdownEditor,
              !editor.showingFind, !editor.showingLink else { return }
        editor.focus()
    }

    // A pill is not focused when it appears, so VoiceOver would otherwise miss it.
    private func announceProblem(_ message: PadMessage) {
        let announcement = [message.text, message.hint].compactMap(\.self).joined(separator: " ")
        NSAccessibility.post(element: (nativeWindow as NSObject?) ?? NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: "Error: \(announcement)",
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Shows a decision as an alert and waits for it. The document stays busy until the alert closes.
    func confirm(_ alert: PadAlert) async -> Bool {
        guard self.alert == nil else { return false }
        self.alert = alert
        let window = nativeWindow?.isVisible == true ? nativeWindow : nil
        return await withCheckedContinuation { continuation in
            presentAlert(alert, window) { confirmed in
                self.alert = nil
                continuation.resume(returning: confirmed)
            }
        }
    }

    var windowSize: NSSize? { panel?.frame.size }
    /// The configured default size for this document's kind of window.
    var defaultWindowSize: NSSize {
        guard let appSettings else { return isQuickPad ? PadWindowSize.quickPad : PadWindowSize.fileWindow }
        return isQuickPad ? NSSize(width: appSettings.quickPadWidth, height: appSettings.quickPadHeight)
            : NSSize(width: appSettings.fileWindowWidth, height: appSettings.fileWindowHeight)
    }
    var nativeWindow: NSWindow? { panel }

    func restoreDefaultSize() { panel?.restoreDefaultSize() }
    func constrainWindowToScreens() { panel?.constrainToAvailableScreen() }

    func recordDiagnostic(_ activity: PadDiagnostics.Activity) {
        appSettings?.diagnostics.record(activity, scope: diagnosticScope, format: currentFormat)
    }

    func report(_ error: any Error, during context: PadProblem.Context, observedBytes: Data? = nil) {
        appSettings?.diagnostics.record(.error, scope: diagnosticScope, format: currentFormat,
                                        code: PadMarkdownEditorController.diagnosticCode(error))
        if let editor = markdownEditor { appSettings?.diagnostics.captureIncident(from: editor) }
        notice = nil
        switch PadProblem(error, during: context) {
        case .message(let message):
            self.error = message
        case .alert(let alert):
            let failure = ReportedReadFailure(documentID: documentID, file: url?.standardizedFileURL,
                                              alert: alert, bytes: observedBytes)
            if context == .read {
                guard failure != reportedReadFailure else { return }
                reportedReadFailure = failure
            } else if (error as? PadError) == .changed, observedBytes != nil {
                reportedReadFailure = failure
            }
            self.error = nil
            present(alert)
        }
    }

    func present(_ alert: PadAlert) {
        // A file that fails to open has no window, and an alert without a window can open where nobody
        // sees it. The alert becomes a sheet on the window the person is using, or on the quick pad,
        // which stays busy, and so visible, until the alert closes.
        // Only open problems happen without a window, so the host's Choose File action still fits.
        if nativeWindow == nil, let workspace {
            let active = workspace.activeDocument
            let host = active !== self && active.nativeWindow?.isVisible == true ? active : workspace.quickPad
            if host !== self {
                if host.nativeWindow?.isVisible != true { host.show() }
                host.present(alert)
                return
            }
        }
        guard self.alert == nil else { return }
        self.alert = alert
        let window = nativeWindow?.isVisible == true ? nativeWindow : nil
        presentAlert(alert, window) { confirmed in
            self.alert = nil
            guard confirmed, let action = alert.action else { return }
            switch action {
            case .saveAs: Task { await self.saveAs() }
            case .openSettings: self.showSettings()
            case .chooseFile: Task { await (self.workspace?.activeDocument ?? self).openPicker() }
            case .convert, .signOut, .moveToTrash: break
            }
        }
    }

    func updateTitle() {
        panel?.representedURL = url
        panel?.title = isQuickPad ? "PadPad: \(displayName)" : displayName
    }

    func show() {
        dismissedAt = nil
        markdownEditor?.allowsFocus = !onboarding.isPresented && currentFormat.usesEditor
        if onboarding.isPresented { isActive = false }
        guard presentsWindow else { return }
        if panel == nil {
            panel = isQuickPad ? PadPanel(files: self) : PadFileWindow(files: self)
        }
        updateTitle()
        if !isQuickPad { NSApp.activate() }
        // Focus cannot succeed before the window is key.
        if panel?.isMiniaturized == true { panel?.deminiaturize(nil) }
        panel?.makeKeyAndOrderFront(nil)
    }

    var dialogParent: NSWindow? {
        if let panel, panel.isVisible { return panel }
        return NSApp.keyWindow
    }
}
