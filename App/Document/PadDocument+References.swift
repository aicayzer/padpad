import AppKit

// Showing a document's images and following its wiki links. PadPad only shows them: it never adds, stores or
// manages an image, and a paste or drop of one stays refused.
extension PadDocument {
    /// The folder a document's references are relative to. A draft has none.
    var referenceFolder: URL? { url?.deletingLastPathComponent() }

    func connectReferences(to editor: PadMarkdownEditorController) {
        editor.references.context = { [weak self] in
            guard let self, let folder = self.referenceFolder else { return (nil, nil) }
            return (folder, self.workspace?.folderAccess.folder(covering: folder))
        }
        editor.onOpenWikiLink = { [weak self] target in
            guard let self else { return }
            Task { await self.openWikiLink(target) }
        }
        editor.onOpenFile = { [weak self] reference in
            guard let self else { return }
            Task { await self.openFileReference(reference) }
        }
    }

    /// Opens the note a wiki link names in its own window, found as Obsidian finds it: by name, without case,
    /// in this file's folder and the folders inside it, nearest first, preferring Markdown.
    func openWikiLink(_ target: String) async {
        let name = target.trimmingCharacters(in: .whitespaces)
        // A link to a heading in this note leaves it open where it is.
        guard !name.isEmpty else { return }
        guard let folder = referenceFolder else {
            report(PadReferenceError.unsavedDraft, during: .reference)
            return
        }
        guard let query = PadFileFinder.Query.note(name) else {
            report(PadReferenceError.noteNotFound(name), during: .reference)
            return
        }
        var result = await findNote(query, in: folder)
        if result == .noAccess, await requestFolderAccess(for: folder) {
            result = await findNote(query, in: folder)
        }
        switch result {
        case .found(let note):
            if let workspace { workspace.open(note) } else { open(note) }
        case .notFound:
            report(PadReferenceError.noteNotFound(name), during: .reference)
        case .noAccess:
            // The person kept the folder closed; the link stays as it is.
            break
        }
    }

    private func findNote(_ query: PadFileFinder.Query, in folder: URL) async -> PadFileFinder.Result {
        let root = workspace?.folderAccess.folder(covering: folder)
        let finder = PadFileFinder()
        return await Task.detached { finder.find(query, in: folder, within: root) }.value
    }

    /// A file card's Open button, or a placeholder's Allow Access button. A local image PadPad can't read asks for
    /// its folder; a missing one says so; anything else opens in the app that handles it.
    func openFileReference(_ reference: PadFileReference) async {
        guard let editor = markdownEditor else { return }
        let location = PadReferenceLocation(reference, folder: referenceFolder)
        switch location {
        case .unavailable: return
        case .remote(let url): NSWorkspace.shared.open(url); return
        case .file, .named: break
        }
        let (folder, root) = editor.references.context()
        switch await editor.references.resolver.load(reference, folder: folder, root: root) {
        case .needsAccess(let folder):
            await requestFolderAccess(for: folder)
        case .missing:
            report(PadReferenceError.fileNotFound(reference.fileName), during: .reference)
        case .image, .notImage, .tooLarge, .failed:
            if case .file(let file) = location { NSWorkspace.shared.open(file) }
        case .unavailable:
            break
        }
    }

    /// Asks the person for access to `folder`, remembers it, and shows the references it makes readable.
    @discardableResult
    func requestFolderAccess(for folder: URL) async -> Bool {
        guard let workspace, !isBusy else { return false }
        operation = .filePanel
        defer { operation = nil }
        do {
            guard let granted = try await workspace.folderAccess.request(folder, in: dialogParent) else { return false }
            workspace.referencesBecameReadable(in: granted, for: self)
            return true
        } catch {
            report(PadReferenceError.folderUnavailable, during: .reference)
            return false
        }
    }
}
