import AppKit
import Darwin

// Reading, saving, renaming and sharing files, and the save folder.
extension PadDocument {
    func prepareToTerminate() async -> Bool {
        guard !isBusy else { return false }
        operation = .transition
        let captured = await captureLatestEditor()
        operation = nil
        return captured && canTerminate()
    }

    func chooseFolder(parent: NSWindow? = nil) async {
        guard !isBusy else { return }
        operation = .filePanel
        defer { operation = nil }
        let chosen: URL?
        if let selectSaveFolder {
            chosen = selectSaveFolder(folder)
        } else {
            let picker = saveFolderPicker(directory: folder)
            chosen = await present(picker, parent: parent ?? dialogParent) == .OK ? picker.url : nil
        }
        guard let chosen else { return }
        do {
            try rememberSaveFolder(chosen)
            folderError = nil
        } catch { folderError = "PadPad can’t use this folder. Choose another one." }
    }

    private func saveFolderPicker(directory: URL) -> NSOpenPanel {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = true
        picker.prompt = "Use Folder"
        picker.message = "Choose a folder for quick-pad files. PadPad will remember your choice."
        picker.directoryURL = directory
        return picker
    }

    private func rememberSaveFolder(_ chosen: URL) throws {
        let accessing = chosen.startAccessingSecurityScopedResource()
        do {
            guard try chosen.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw PadError.missingFolder
            }
            let data = try chosen.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            folderScope?.stopAccessingSecurityScopedResource()
            defaults.set(data, forKey: Self.folderBookmarkKey)
            folder = chosen
            folderScope = accessing ? chosen : nil
        } catch {
            if accessing { chosen.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    private func obtainSaveFolderAccess() throws -> Bool {
        guard !hasSaveFolderAccess else { return true }
        // Close, New Draft, and Quit wait synchronously for a save decision.
        // Keep their transition locked while the native folder chooser runs.
        let previousOperation = operation
        operation = .filePanel
        defer { operation = previousOperation }
        let chosen: URL?
        if let selectSaveFolder {
            chosen = selectSaveFolder(folder)
        } else {
            NSApp.activate()
            let picker = saveFolderPicker(directory: folder)
            chosen = picker.runModal() == .OK ? picker.url : nil
        }
        guard let chosen else { return false }
        try rememberSaveFolder(chosen)
        guard hasSaveFolderAccess else { throw PadError.missingFolder }
        return true
    }

    func forgetSaveFolder() {
        folderScope?.stopAccessingSecurityScopedResource()
        folderScope = nil
        defaults.removeObject(forKey: Self.folderBookmarkKey)
        folder = Self.downloadsFolder
    }

    /// Asks for a file to open in its own window. `directory` is where the panel starts.
    func openPicker(startingAt directory: URL? = nil) async {
        guard !isBusy else { return }
        operation = .filePanel
        defer { operation = nil }
        guard await captureLatestEditor() else { return }
        let chosen = if let selectOpenFile { await selectOpenFile() } else { await presentOpenPanel(directory: directory) }
        guard let chosen else { return }
        if let workspace { workspace.open(chosen) } else { openDocument(chosen) }
    }

    private func presentOpenPanel(directory: URL?) async -> URL? {
        let picker = NSOpenPanel()
        picker.directoryURL = directory
        picker.allowedContentTypes = PadFormat.allCases.map(\.contentType)
        picker.allowsOtherFileTypes = false
        guard await present(picker, parent: dialogParent) == .OK else { return nil }
        return picker.url
    }

    func open(_ file: URL) {
        if let workspace { workspace.open(file); return }
        if synchronizeEditorThen({ self.open(file) }) { return }
        guard !isBusy else { return }
        operation = .transition
        defer { operation = nil }
        openDocument(file)
    }

    /// Loads a file into this document. The workspace opens each file in a new file window; tests also load
    /// files into a quick pad without a workspace. Onboarding belongs to the quick pad, which the workspace never
    /// opens a file into, so opening never involves it.
    @discardableResult
    func openDocument(_ file: URL) -> Bool {
        // RTFD packages are not supported; their extension is refused like any other type.
        guard let format = PadFormat(rawValue: file.pathExtension.lowercased()) else {
            if isQuickPad || url != nil { show() }
            report(PadError.unsupported, during: .open)
            return false
        }
        if file.standardizedFileURL == url?.standardizedFileURL {
            refreshCurrentFile()
            show()
            return true
        }
        let accessing = file.startAccessingSecurityScopedResource()
        do {
            // An RTF file that holds content PadPad can't keep throws here, before anything is replaced.
            let (bytes, content) = try format.read(file)
            guard finishCurrent() else {
                if accessing { file.stopAccessingSecurityScopedResource() }
                return false
            }
            documentScope?.stopAccessingSecurityScopedResource()
            documentScope = accessing ? file : nil
            startsInReadingMode = true
            documentID = UUID()
            url = file
            pendingReadingDocumentID = currentFormat.usesEditor ? documentID : nil
            text = content
            savedText = content
            baseline = bytes
            dismissedAt = nil
            pendingName = nil
            error = nil
            reportedReadFailure = nil
            notice = nil
            panel?.prepareReading()
            reloadEditor()
            show()
            return true
        } catch {
            if accessing { file.stopAccessingSecurityScopedResource() }
            if isQuickPad || url != nil { show() }
            report(error, during: .open)
            return false
        }
    }

    func refreshIfNeeded() {
        guard url != nil, !isBusy, !onboarding.isPresented else { return }
        // A newly mounted web editor has already received the disk contents.
        if let editor = markdownEditor, !editor.isReady { return }
        if synchronizeEditorThen({ self.refreshIfNeeded() }) { return }
        refreshCurrentFile()
    }

    private func refreshCurrentFile() {
        guard let url else { return }
        var observedBytes: Data?
        do {
            let bytes = try Data(contentsOf: url)
            observedBytes = bytes
            if isDirty {
                if currentFormat != .rtf, String(data: bytes, encoding: .utf8) == nil { throw PadError.encoding }
                guard bytes == baseline else { throw PadError.changed }
            } else if currentFormat == .rtf, bytes == baseline {
                // Converting unchanged bytes again would only reset the editor.
            } else {
                // A refused RTF change keeps the old baseline, so a later save reports the conflict.
                let content = try currentFormat.decode(bytes)
                text = content
                savedText = content
                baseline = bytes
                notice = nil
                reloadEditor()
            }
            error = nil
            reportedReadFailure = nil
        } catch {
            let failure = error as NSError
            // Only a confirmed missing file permits discarding a clean quick pad.
            // Permission, decoding and snapshot failures retain recoverable text.
            if isQuickPad, !isDirty, failure.domain == NSCocoaErrorDomain,
               failure.code == NSFileReadNoSuchFileError {
                resetDocument()
                return
            }
            report(error, during: .read, observedBytes: observedBytes)
        }
    }

    func save() {
        if synchronizeEditorThen({ self.save() }) { return }
        // While Save to is Marfa, the quick pad's draft saves there, as a note window's does.
        if keepsInMarfa || savesToMarfa {
            guard !isBusy, marfaLink != nil || isDirty else { return }
            Task { await saveToMarfa() }
            return
        }
        // A draft with nothing in it never becomes a file, including through the keyboard shortcut.
        guard !isBusy, url != nil || isDirty else { return }
        saveCurrent()
    }

    /// A file window has a path to copy. A draft with text saves first, as Save does. A note from All Notes has no file.
    var canCopyPath: Bool { url != nil || (hasDraftToSave && marfaNoteID == nil) }

    /// A draft that can become a file: it has unsaved text, or its text is kept in Marfa.
    var hasDraftToSave: Bool { isDirty || (keepsInMarfa && marfaLink != nil) }

    func copyFilePath() {
        if let url {
            guard !isBusy else { return }
            copyPath(url.path)
            announceFile("Path copied")
            return
        }
        guard hasDraftToSave else { return }
        if synchronizeEditorThen({ self.copyFilePath() }) { return }
        guard !isBusy, hasDraftToSave else { return }
        saveCurrent(copyingPath: true)
    }

    func saveCurrent(copyingPath: Bool = false) {
        recordDiagnostic(.save)
        let namesFile = url == nil && fileStem == nil
        var observedBytes: Data?
        do {
            if let url {
                let bytesOnDisk = try Data(contentsOf: url)
                observedBytes = bytesOnDisk
                guard bytesOnDisk == baseline else { throw PadError.changed }
                // An up-to-date file is never rewritten; for RTF, writing would also restyle the whole file.
                if !isDirty {
                    announceFile("Saved")
                    error = nil
                    reportedReadFailure = nil
                    recordDiagnostic(.saveSucceeded)
                    return
                }
                // Conversion finishes before the atomic write, so a failure never leaves partial bytes.
                let bytes = try currentFormat.encode(text)
                try bytes.write(to: url, options: .atomic)
                baseline = bytes
                savedText = text
                rememberInHistory()
                announceFile("Saved")
            } else {
                guard try obtainSaveFolderAccess() else { return }
                let bytes = try currentFormat.encode(text)
                let destination: URL
                if let fileStem {
                    destination = folder.appending(path: try PadFilename.filename(stem: fileStem, extension: currentFormat.rawValue))
                    guard !FileManager.default.fileExists(atPath: destination.path) else { throw PadError.nameExists }
                    try bytes.write(to: destination, options: .withoutOverwriting)
                } else {
                    destination = try saveGeneratedFile(bytes)
                }
                url = destination
                stopKeepingInMarfa()
                forgetRecoveredDraft(because: .savedAsFile)
                pendingName = nil
                baseline = bytes
                savedText = text
                documentScope = folder.startAccessingSecurityScopedResource() ? folder : nil
                rememberInHistory()
                // Relative images now have a folder to resolve against.
                markdownEditor?.refreshReferences()
                if copyingPath || drafts.copiesPathOnSave {
                    copyPath(destination.path)
                    announceFile("Saved. Path copied.")
                } else {
                    announceFile("Saved")
                }
            }
            error = nil
            reportedReadFailure = nil
            updateTitle()
            recordDiagnostic(.saveSucceeded)
        } catch { report(error, during: namesFile ? .nameFormat : .save, observedBytes: observedBytes) }
    }

    func saveAs(targetFormat: PadFormat? = nil, continuingFromShare: Bool = false) async {
        guard continuingFromShare || !isBusy else { return }
        operation = .filePanel
        defer { operation = nil }
        guard await captureLatestEditor() else { return }
        // A draft with nothing in it never becomes a file.
        guard url != nil || hasDraftToSave else { return }
        let previousFormat = currentFormat
        let saveFormat = targetFormat ?? currentFormat
        let id = documentID
        var content = text
        let directory = url?.deletingLastPathComponent() ?? folder
        let suggestion: (name: String, number: Int?)
        do {
            if let url {
                let name = targetFormat == nil ? url.lastPathComponent
                    : url.deletingPathExtension().appendingPathExtension(saveFormat.rawValue).lastPathComponent
                suggestion = (name, nil)
            } else if let fileStem {
                suggestion = (try PadFilename.filename(stem: fileStem, extension: saveFormat.rawValue), nil)
            } else {
                let now = currentDate()
                let generated = try PadFilename.available(in: directory, parts: drafts.nameParts, format: saveFormat,
                                                             now: now, number: drafts.startingNumber(on: now))
                guard generated.number < Int.max else { throw PadError.invalidName }
                suggestion = (generated.url.lastPathComponent, generated.number)
            }
        } catch {
            report(error, during: url == nil && fileStem == nil ? .nameFormat : .saveAs)
            return
        }
        let destination = if let selectSaveFile {
            await selectSaveFile(directory, suggestion.name)
        } else {
            await presentSavePanel(directory: directory, name: suggestion.name, targetFormat: targetFormat)
        }
        guard let destination, documentID == id else { return }
        let accessing = destination.startAccessingSecurityScopedResource()
        var observedBytes: Data?
        do {
            guard let destinationFormat = PadFormat(rawValue: destination.pathExtension.lowercased()) else { throw PadError.unsupported }
            guard workspace?.document(at: destination, excluding: self) == nil else { throw PadError.nameExists }
            if let targetFormat {
                guard destinationFormat == targetFormat else { throw PadError.unsupported }
                guard !FileManager.default.fileExists(atPath: destination.path) else { throw PadError.nameExists }
            }
            if destination.standardizedFileURL == url?.standardizedFileURL {
                let bytes = try Data(contentsOf: destination)
                observedBytes = bytes
                guard bytes == baseline else { throw PadError.changed }
            }
            let unchangedCopy = destinationFormat == previousFormat && content == savedText ? baseline : nil
            var converted = false
            if destinationFormat != previousFormat {
                // The copy converts; the original file keeps its format and bytes.
                guard let conversion = await confirmedConversion(of: content, to: destinationFormat, savingCopy: url != nil),
                      documentID == id else {
                    if accessing { destination.stopAccessingSecurityScopedResource() }
                    return
                }
                converted = conversion.text != content
                content = conversion.text
            }
            // An unedited copy keeps the original bytes, including RTF fonts and colors.
            let bytes = try unchangedCopy ?? destinationFormat.encode(content)
            try bytes.write(to: destination, options: targetFormat == nil ? .atomic : .withoutOverwriting)
            documentScope?.stopAccessingSecurityScopedResource()
            documentScope = accessing ? destination : nil
            url = destination
            stopKeepingInMarfa()
            forgetRecoveredDraft(because: .savedAsFile)
            pendingName = nil
            baseline = bytes
            // A converted copy replaces the text; otherwise a late edit stays unsaved.
            if converted { text = content }
            savedText = content
            // A retained web editor must follow native edits when Save As changes formats.
            if currentFormat != previousFormat {
                reloadEditor()
                show()
                panel?.resumeEditor()
            } else {
                // Relative images now resolve against the new folder.
                markdownEditor?.refreshReferences()
            }
            if let number = suggestion.number, destination.lastPathComponent == suggestion.name {
                drafts.advanceGeneratedNumber(after: number, on: currentDate())
            }
            rememberInHistory()
            error = nil
            reportedReadFailure = nil
            announceFile("Saved")
            updateTitle()
        } catch {
            if accessing { destination.stopAccessingSecurityScopedResource() }
            report(error, during: .saveAs, observedBytes: observedBytes)
        }
    }

    private func presentSavePanel(directory: URL, name: String, targetFormat: PadFormat? = nil) async -> URL? {
        let picker = NSSavePanel()
        picker.allowedContentTypes = PadFormat.allCases.map(\.contentType)
        if let targetFormat {
            picker.allowedContentTypes = [targetFormat.contentType]
            picker.allowsOtherFileTypes = false
        }
        picker.directoryURL = directory
        picker.nameFieldStringValue = name
        guard await present(picker, parent: dialogParent) == .OK else { return nil }
        return picker.url
    }

    /// Lists the quick pad's file in History, as of now. A file window never does.
    private func rememberInHistory(replacing previousKey: String? = nil) {
        guard isQuickPad, let url else { return }
        workspace?.recentPads.record(url, at: currentDate(), replacing: previousKey)
    }

    func share(from anchor: NSView? = nil) {
        if synchronizeEditorThen({ self.share(from: anchor) }) { return }
        guard canShare, let view = anchor ?? panel?.contentView else { return }
        operation = .sharing
        do {
            let picker = NSSharingServicePicker(items: [try shareableURL()])
            let delegate = sharePickerDelegate()
            picker.delegate = delegate
            sharePicker = picker
            shareDelegate = delegate
            let rect = anchor == nil
                ? NSRect(x: view.bounds.maxX - 90, y: view.bounds.maxY - 38, width: 32, height: 24)
                : view.bounds
            picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
            error = nil
        } catch {
            operation = nil
            report(error, during: .share)
        }
    }

    /// The Share menu leads with Save As when there is something to save: a file, or a draft with text, unsaved or
    /// kept in Marfa. An empty draft has nothing to copy.
    var offersSaveAs: Bool { url != nil || hasDraftToSave }

    func sharePickerDelegate() -> PadSharePickerDelegate {
        PadSharePickerDelegate(
            saveAs: offersSaveAs ? { [weak self] in self?.chooseSaveAsFromShare() } : nil,
            onDismiss: { [weak self] in
                // Choosing Save As has already handed the document to its panel.
                if self?.operation == .sharing { self?.operation = nil }
                self?.sharePicker = nil
                self?.shareDelegate = nil
                if self?.panel?.isKeyWindow == false { self?.lostFocus() }
            })
    }

    /// The Share menu's first item: saves a copy anywhere on the Mac. The document stays busy from this moment, so
    /// the menu closing cannot count as the quick pad losing focus before the panel opens.
    func chooseSaveAsFromShare() {
        operation = .filePanel
        Task { await saveAs(continuingFromShare: true) }
    }

    /// The file to share: the saved file when it is up to date, otherwise a copy of the current text. An empty
    /// draft shares an empty file, named as the draft would be saved.
    func shareableURL(in temporaryFolder: URL = FileManager.default.temporaryDirectory) throws -> URL {
        if let url, !isDirty, let current = try? Data(contentsOf: url), current == baseline { return url }
        let directory = temporaryFolder.appending(path: "PadShare-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name: String
        if let url { name = url.lastPathComponent }
        else if let fileStem { name = "\(fileStem).\(currentFormat.rawValue)" }
        else { name = drafts.nextName(in: folder, format: currentFormat, now: currentDate()) ?? "Draft.\(currentFormat.rawValue)" }
        let snapshot = directory.appending(path: name)
        try currentFormat.encode(text).write(to: snapshot, options: .atomic)
        return snapshot
    }

    func finishCurrent(retainingDocument: Bool = false) -> Bool {
        if keepsInMarfa {
            // A pad kept in Marfa is finished once its text and title are safe there. Hiding queues them. Other
            // transitions flush first, so a pad still not safe here didn't reach the copy and gets the usual decision.
            if marfaHoldsText() { return true }
            if retainingDocument {
                queueMarfaSend()
                return true
            }
        } else {
            guard isDirty else { return true }
        }
        if isQuickPad && drafts.saveAutomatically && marfa?.settings.isOn != true {
            saveCurrent()
            return !isDirty
        }
        // Hiding retains both scratch and file edits. Only destructive transitions need a decision.
        if retainingDocument { return true }
        if url != nil || !text.isEmpty {
            switch resolveUnsavedChanges?() ?? confirmUnsavedChanges() {
            case .cancel: return false
            case .save:
                saveCurrent()
                return !isDirty
            case .discard:
                text = savedText
                // An emptied draft starts over, without its name, error or item, so nothing sends the blank the person
                // chose over the item it was kept in.
                if url == nil, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { startOverWithoutItem() }
                reloadEditor()
            }
        } else {
            resetDocument()
        }
        return true
    }

    func canTerminate() -> Bool {
        guard !isBusy else { return false }
        operation = .transition
        defer { operation = nil }
        return keepRecoveredDraftThroughQuit() ?? finishCurrent()
    }

    func revealInFinder() {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func captureForReset() async -> Bool {
        guard !isBusy else { return false }
        operation = .transition
        defer { operation = nil }
        return await captureLatestEditor()
    }

    func closeFileWindow() async {
        guard !isBusy else { return }
        operation = .transition
        let captured = await captureLatestEditor()
        operation = nil
        guard captured else { return }
        operation = .transition
        defer { operation = nil }
        if keepsInMarfa {
            // A note kept in Marfa closes once its text is safe there; otherwise it asks, and Save sends it again.
            if !(await flushToMarfa()) {
                let decision: PadUnsavedChangesDecision
                if let resolveUnsavedChanges { decision = resolveUnsavedChanges() }
                else { decision = await confirmFileClose() }
                switch decision {
                case .cancel: show(); return
                case .save:
                    guard await sendSave() else { show(); return }
                case .discard:
                    text = savedText
                    dropMarfaLink()
                }
            }
            marfaPause.cancel()
        } else if isDirty {
            let decision: PadUnsavedChangesDecision
            if let resolveUnsavedChanges { decision = resolveUnsavedChanges() }
            else { decision = await confirmFileClose() }
            switch decision {
            case .cancel: show(); return
            case .save:
                saveCurrent()
                guard !isDirty else { show(); return }
            case .discard:
                text = savedText
                forgetRecoveredDraft(because: .discarded)
            }
        } else if recoveredDraft != nil {
            // An emptied draft still keeps the text Marfa didn't take on disk, so only the person deletes it.
            let decision: PadUnsavedChangesDecision
            if let resolveUnsavedChanges { decision = resolveUnsavedChanges() }
            else { decision = await confirmDiscardRecoveredDraft() }
            guard decision == .discard else { show(); return }
            forgetRecoveredDraft(because: .discarded)
        }
        isActive = false
        markdownEditor?.allowsFocus = false
        markdownEditor?.references.clear()
        panel?.finishClosing()
        panel = nil
        documentScope?.stopAccessingSecurityScopedResource()
        documentScope = nil
        folderScope?.stopAccessingSecurityScopedResource()
        folderScope = nil
        workspace?.didClose(self)
    }

    func requestRename() {
        guard isActive, !isBusy, !onboarding.isPresented else { return }
        renameRequest += 1
    }

    /// Takes the name the person left in the name field. A name left as it was changes nothing, so clicking into the
    /// name and out again never renames. A note's title in Marfa is taken as typed, with any character: only a file
    /// name has to be one the file system allows.
    @discardableResult
    func commitName(_ draft: String) -> Bool {
        let current = editableName
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft != current, trimmed != current else { return true }
        guard namesMarfaNote else { return rename(to: draft) }
        guard !isBusy else { return false }
        guard !trimmed.isEmpty else {
            report(PadError.emptyTitle, during: .rename)
            return false
        }
        pendingName = trimmed
        scheduleMarfaSend()
        error = nil
        announceFile("Renamed")
        updateTitle()
        return true
    }

    /// Whether the pad's name is the title of its note in Marfa, rather than a file's name: it is kept in Marfa, is a
    /// note window, or goes to Marfa when it is saved, also before it has an item.
    var namesMarfaNote: Bool {
        url == nil && (keepsInMarfa || savesToMarfa || marfaNoteID != nil)
    }

    /// The pad's name as a file name stem, when it can be one. A note's title in Marfa may hold characters a file
    /// name can't, and a file saved from it is then named as Save names a new draft.
    var fileStem: String? {
        pendingName.flatMap { try? PadFilename.validatedStem($0) }
    }

    @discardableResult
    func rename(to input: String) -> Bool {
        guard !isBusy else { return false }
        var observedBytes: Data?
        do {
            let fileExtension = url?.pathExtension ?? currentFormat.rawValue
            let stem = try PadFilename.validatedStem(input)
            let name = try PadFilename.filename(stem: stem, extension: fileExtension)
            if let source = url {
                let destination = source.deletingLastPathComponent().appending(path: name)
                if destination != source {
                    guard canRenameInContainingFolder(source) else { throw PadError.renamePermission }
                    let bytes = try Data(contentsOf: source)
                    observedBytes = bytes
                    guard bytes == baseline else { throw PadError.changed }
                    let previousKey = PadRecentPads.key(for: source)
                    // Exclusive rename prevents an existing destination from being replaced, including races.
                    let result = source.withUnsafeFileSystemRepresentation { sourcePath in
                        destination.withUnsafeFileSystemRepresentation { destinationPath in
                            renameatx_np(AT_FDCWD, sourcePath!, AT_FDCWD, destinationPath!, UInt32(RENAME_EXCL))
                        }
                    }
                    guard result == 0 else {
                        switch errno {
                        case EEXIST: throw PadError.nameExists
                        case EACCES, EPERM: throw PadError.renamePermission
                        default: throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                        }
                    }
                    url = destination
                    if documentScope?.standardizedFileURL == source.standardizedFileURL {
                        documentScope?.stopAccessingSecurityScopedResource()
                        documentScope = nil
                    }
                    rememberInHistory(replacing: previousKey)
                }
            } else {
                let destination = folder.appending(path: name)
                // Draft names refer to the configured save folder. Reject a
                // collision now, while Save still guards against later races.
                // A note in Marfa has no file, so no file can take its name.
                if !(keepsInMarfa || savesToMarfa || marfaNoteID != nil) {
                    var attributes = stat()
                    let exists = destination.withUnsafeFileSystemRepresentation { lstat($0!, &attributes) == 0 }
                    guard !exists else { throw PadError.nameExists }
                }
                pendingName = stem
                // The name is the title of the item a pad kept in Marfa is kept in.
                scheduleMarfaSend()
            }
            error = marfaStandingMessage
            announceFile("Renamed")
            updateTitle()
            return true
        } catch {
            report(error, during: .rename, observedBytes: observedBytes)
            return false
        }
    }

    private func canRenameInContainingFolder(_ source: URL) -> Bool {
        guard documentScope?.standardizedFileURL == source.standardizedFileURL else { return true }
        // A grant for one file does not authorize its new sibling name. Save As can request that grant.
        let directory = source.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents
        let authorizedFolders = [FileManager.default.temporaryDirectory] + [folderScope].compactMap { $0 }
        return authorizedFolders.contains { directory.starts(with: $0.resolvingSymlinksInPath().pathComponents) }
    }

    private func saveGeneratedFile(_ bytes: Data) throws -> URL {
        let now = currentDate()
        while true {
            let candidate = try PadFilename.available(in: folder, parts: drafts.nameParts, format: currentFormat,
                                                         now: now, number: drafts.startingNumber(on: now))
            guard candidate.number < Int.max else { throw PadError.invalidName }
            do {
                try bytes.write(to: candidate.url, options: .withoutOverwriting)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
            drafts.advanceGeneratedNumber(after: candidate.number, on: now)
            return candidate.url
        }
    }

    private func present(_ picker: NSSavePanel, parent: NSWindow?) async -> NSApplication.ModalResponse {
        NSApp.activate()
        if let parent, parent.isVisible {
            parent.makeKeyAndOrderFront(nil)
            return await picker.beginSheetModal(for: parent)
        }
        return await picker.begin()
    }

    private func confirmFileClose() async -> PadUnsavedChangesDecision {
        let alert = NSAlert()
        if recoveredDraft != nil {
            // Discarding here deletes the whole kept draft, not only the edits.
            alert.messageText = "Save “\(displayName)”?"
            alert.informativeText = "If you don’t save it, the text Marfa didn’t take is deleted."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Discard")
            alert.buttons.last?.hasDestructiveAction = true
        } else {
            alert.messageText = "Save changes to “\(displayName)”?"
            alert.informativeText = "Your changes haven’t been saved."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Discard Changes")
        }
        alert.addButton(withTitle: "Cancel")
        guard let parent = dialogParent else {
            return recoveredDraft == nil ? confirmUnsavedChanges() : runAboveWindow(alert, choices: [.save, .discard])
        }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: parent) { response in
                switch response {
                case .alertFirstButtonReturn: continuation.resume(returning: .save)
                case .alertSecondButtonReturn: continuation.resume(returning: .discard)
                default: continuation.resume(returning: .cancel)
                }
            }
        }
    }

    private func confirmDiscardRecoveredDraft() async -> PadUnsavedChangesDecision {
        let alert = NSAlert()
        alert.messageText = "Discard this draft?"
        alert.informativeText = "If you discard this draft, the text Marfa didn’t take is deleted."
        alert.addButton(withTitle: "Discard")
        alert.buttons.first?.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard let parent = dialogParent else {
            return alert.runModal() == .alertFirstButtonReturn ? .discard : .cancel
        }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: parent) { response in
                continuation.resume(returning: response == .alertFirstButtonReturn ? .discard : .cancel)
            }
        }
    }

    func confirmUnsavedChanges() -> PadUnsavedChangesDecision {
        let alert = NSAlert()
        alert.messageText = "Save changes?"
        alert.informativeText = "Save your changes to “\(displayName)” before continuing."
        alert.addButton(withTitle: "Save Changes")
        alert.addButton(withTitle: "Discard Changes")
        alert.addButton(withTitle: "Cancel")
        return runAboveWindow(alert, choices: [.save, .discard])
    }

    /// Asks about a draft with text Marfa didn't take that quitting can't write to disk.
    func confirmQuit(_ question: PadRecoveredDraftQuestion) -> PadUnsavedChangesDecision {
        let alert = NSAlert()
        switch question {
        case .saveEdits:
            alert.messageText = "Save changes to “\(displayName)”?"
            alert.informativeText = "PadPad couldn’t keep your changes to this draft. If you don’t save them, they’re lost. The draft stays as it was."
            alert.addButton(withTitle: "Save Changes")
            alert.addButton(withTitle: "Discard Changes")
        case .saveDraft:
            alert.messageText = "Save “\(displayName)”?"
            alert.informativeText = "PadPad couldn’t keep the text Marfa didn’t take. If you don’t save it, it’s deleted."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Discard")
            alert.buttons.last?.hasDestructiveAction = true
        case .discardDraft:
            alert.messageText = "Discard this draft?"
            alert.informativeText = "PadPad couldn’t keep the text Marfa didn’t take. If you quit, that text is deleted."
            alert.addButton(withTitle: "Discard")
            alert.buttons.first?.hasDestructiveAction = true
        }
        alert.addButton(withTitle: "Cancel")
        return runAboveWindow(alert, choices: question == .discardDraft ? [.discard] : [.save, .discard])
    }

    /// Runs an alert centered above this window. `choices` answer its buttons in order; any other button cancels.
    private func runAboveWindow(_ alert: NSAlert, choices: [PadUnsavedChangesDecision]) -> PadUnsavedChangesDecision {
        // Lay out before attaching: resizing an attached alert can offset it from its owner.
        alert.layout()
        let parent = dialogParent
        let screen = parent?.screen ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            alert.window.setFrameOrigin(NSPoint(x: frame.midX - alert.window.frame.width / 2,
                                                y: frame.midY - alert.window.frame.height / 2))
        }
        // Keep the alert above a floating Pad without raising unrelated windows.
        parent?.addChildWindow(alert.window, ordered: .above)
        defer { parent?.removeChildWindow(alert.window) }
        NSApp.activate()
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return choices.indices.contains(index) ? choices[index] : .cancel
    }
}

final class PadSharePickerDelegate: NSObject, NSSharingServicePickerDelegate {
    let onDismiss: () -> Void
    private let saveAs: (() -> Void)?

    init(saveAs: (() -> Void)?, onDismiss: @escaping () -> Void) {
        self.saveAs = saveAs
        self.onDismiss = onDismiss
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker, sharingServicesForItems items: [Any],
                              proposedSharingServices proposed: [NSSharingService]) -> [NSSharingService] {
        guard let saveAs else { return proposed }
        let image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil) ?? NSImage()
        return [NSSharingService(title: "Save As…", image: image, alternateImage: nil, handler: saveAs)] + proposed
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        onDismiss()
    }
}
