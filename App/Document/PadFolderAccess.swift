import AppKit

/// Folders the person let PadPad read, so it can show a document's images and open its linked notes.
/// Each grant is an app-scoped security bookmark, so it lasts across launches, and it covers every folder inside.
/// Reset App forgets them.
@MainActor
final class PadFolderAccess {
    static let bookmarksKey = "pad.folderGrants"

    private let defaults: UserDefaults
    /// Granted folders PadPad is reading through their security scope.
    private(set) var folders: [URL] = []
    private var scoped: [URL] = []
    /// Asks the person for a folder, starting at the one given. Tests replace it.
    var chooseFolder: @MainActor (URL, NSWindow?) async -> URL? = PadFolderAccess.presentPanel

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let stored = defaults.array(forKey: Self.bookmarksKey) as? [Data] ?? []
        // Bookmarks that no longer resolve are dropped; stale ones are renewed. Each kept bookmark matches `folders`.
        var kept: [Data] = []
        for data in stored {
            var stale = false
            guard let folder = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil,
                                        bookmarkDataIsStale: &stale) else { continue }
            if folder.startAccessingSecurityScopedResource() { scoped.append(folder) }
            folders.append(folder)
            let refreshed = stale ? try? folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil,
                                                              relativeTo: nil) : nil
            kept.append(refreshed ?? data)
        }
        if kept != stored { store(kept) }
    }

    /// The outermost granted folder that holds `url`, which bounds how far a search may widen.
    func folder(covering url: URL) -> URL? {
        folders.filter { Self.contains($0, url) }.min { $0.pathComponents.count < $1.pathComponents.count }
    }

    /// Remembers a folder the person chose. A grant inside another one adds nothing; one around others replaces them.
    func grant(_ folder: URL) throws {
        let accessing = folder.startAccessingSecurityScopedResource()
        do {
            guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            if folders.contains(where: { Self.contains($0, folder) }) {
                if accessing { folder.stopAccessingSecurityScopedResource() }
                return
            }
            let data = try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            var bookmarks = defaults.array(forKey: Self.bookmarksKey) as? [Data] ?? []
            var index = folders.count - 1
            while index >= 0 {
                if Self.contains(folder, folders[index]) {
                    let replaced = folders.remove(at: index)
                    if index < bookmarks.count { bookmarks.remove(at: index) }
                    if let scope = scoped.firstIndex(of: replaced) {
                        scoped.remove(at: scope).stopAccessingSecurityScopedResource()
                    }
                }
                index -= 1
            }
            folders.append(folder)
            if accessing { scoped.append(folder) }
            store(bookmarks + [data])
        } catch {
            if accessing { folder.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    /// Asks for access to a folder, starting at `folder`, and remembers the choice. Returns the folder granted.
    func request(_ folder: URL, in window: NSWindow?) async throws -> URL? {
        guard let chosen = await chooseFolder(folder, window) else { return nil }
        try grant(chosen)
        return chosen
    }

    /// Forgets every grant, for Reset App.
    func reset() {
        for folder in scoped { folder.stopAccessingSecurityScopedResource() }
        scoped = []
        folders = []
        defaults.removeObject(forKey: Self.bookmarksKey)
    }

    private func store(_ bookmarks: [Data]) {
        if bookmarks.isEmpty { defaults.removeObject(forKey: Self.bookmarksKey) }
        else { defaults.set(bookmarks, forKey: Self.bookmarksKey) }
    }

    /// Whether `url` is `folder` or inside it.
    nonisolated static func contains(_ folder: URL, _ url: URL) -> Bool {
        let parent = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let child = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return child.starts(with: parent)
    }

    private static func presentPanel(_ folder: URL, _ window: NSWindow?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Allow"
        panel.message = "Allow access to this folder to show its images and open linked notes. PadPad will remember your choice."
        panel.directoryURL = folder
        NSApp.activate()
        let response: NSApplication.ModalResponse
        if let window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        return response == .OK ? panel.url : nil
    }
}
