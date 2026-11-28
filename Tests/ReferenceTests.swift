import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Pad

@MainActor
@Suite struct ReferenceTests {
    // MARK: Locations

    @Test func pathsResolveAgainstTheDocumentFolder() {
        let folder = URL(filePath: "/Notes/Daily", directoryHint: .isDirectory)
        func location(_ target: String, in folder: URL? = folder) -> PadReferenceLocation {
            PadReferenceLocation(PadFileReference(kind: .path, target: target), folder: folder)
        }
        #expect(location("photo.png") == .file(URL(filePath: "/Notes/Daily/photo.png")))
        #expect(location("assets/My%20Photo.png") == .file(URL(filePath: "/Notes/Daily/assets/My Photo.png")))
        #expect(location("<assets/My Photo.png>") == .file(URL(filePath: "/Notes/Daily/assets/My Photo.png")))
        #expect(location("../images/a.png") == .file(URL(filePath: "/Notes/images/a.png")))
        #expect(location("a.png?raw=1") == .file(URL(filePath: "/Notes/Daily/a.png")))
        #expect(location("/Users/me/Pictures/b.jpg") == .file(URL(filePath: "/Users/me/Pictures/b.jpg")))
        #expect(location("file:///Users/me/Pictures/c%20d.png") == .file(URL(filePath: "/Users/me/Pictures/c d.png")))
        #expect(location("https://example.com/a.png") == .remote(URL(string: "https://example.com/a.png")!))
        #expect(location("HTTP://example.com/a b.png") == .remote(URL(string: "HTTP://example.com/a%20b.png")!))
        #expect(location("data:image/png;base64,AAAA") == .unavailable)
        #expect(location("~/Pictures/a.png") == .unavailable)
        #expect(location("") == .unavailable)
        // A draft has no folder, so only absolute and remote references resolve.
        #expect(location("photo.png", in: nil) == .unavailable)
        #expect(location("/tmp/a.png", in: nil) == .file(URL(filePath: "/tmp/a.png")))
        #expect(location("https://example.com/a.png", in: nil) == .remote(URL(string: "https://example.com/a.png")!))
        let embed = PadFileReference(kind: .wiki, target: "diagram.png")
        #expect(PadReferenceLocation(embed, folder: folder) == .named("diagram.png"))
        #expect(PadReferenceLocation(embed, folder: nil) == .unavailable)
    }

    @Test func displayNamesPreferAltTextThenTheFileName() {
        #expect(PadFileReference(kind: .path, target: "a/My%20Photo.png", label: "Sunset").displayName == "Sunset")
        #expect(PadFileReference(kind: .path, target: "a/My%20Photo.png", label: " ").displayName == "My Photo.png")
        #expect(PadFileReference(kind: .path, target: "https://example.com/x/y.jpg").displayName == "y.jpg")
        #expect(PadFileReference(kind: .wiki, target: "Plans/diagram.png").displayName == "diagram.png")
    }

    // MARK: Finding notes and files

    @Test func noteLookupIgnoresCasePrefersTheNearestMatchAndMarkdown() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.write("notes/deep/inner/plan.md")
        try folder.write("notes/nested/Plan.txt")
        try folder.write("notes/nested/PLAN.md")
        try folder.write("notes/current.md")
        let finder = PadFileFinder()
        let notes = folder.url.appending(path: "notes")
        let query = try #require(PadFileFinder.Query.note("plan"))
        // The nearer folder wins, and Markdown wins within it.
        #expect(found(finder.find(query, in: notes)) == path(notes.appending(path: "nested/PLAN.md")))
        let text = try #require(PadFileFinder.Query.note("Plan.txt"))
        #expect(found(finder.find(text, in: notes)) == path(notes.appending(path: "nested/Plan.txt")))
        let nested = try #require(PadFileFinder.Query.note("Inner/Plan"))
        #expect(found(finder.find(nested, in: notes)) == path(notes.appending(path: "deep/inner/plan.md")))
        let missing = try #require(PadFileFinder.Query.note("Elsewhere"))
        #expect(finder.find(missing, in: notes) == .notFound)
        #expect(PadFileFinder.Query.note("  ") == nil)
    }

    @Test func noteLookupMatchesComposedAndDecomposedNames() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.write("Cafe\u{301}.md")
        let query = try #require(PadFileFinder.Query.note("caf\u{E9}"))
        #expect(found(PadFileFinder().find(query, in: folder.url)) == path(folder.url.appending(path: "Cafe\u{301}.md")))
    }

    @Test func lookupWidensToAGrantedFolderOnlyWhenNothingIsNearer() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.write("vault/Projects/Plan.md")
        try folder.write("vault/Daily/today.md")
        let daily = folder.url.appending(path: "vault/Daily")
        let vault = folder.url.appending(path: "vault")
        let query = try #require(PadFileFinder.Query.note("Plan"))
        #expect(PadFileFinder().find(query, in: daily) == .notFound)
        #expect(found(PadFileFinder().find(query, in: daily, within: vault)) == path(vault.appending(path: "Projects/Plan.md")))
        try folder.write("vault/Daily/sub/plan.md")
        #expect(found(PadFileFinder().find(query, in: daily, within: vault)) == path(daily.appending(path: "sub/plan.md")))
        // A root that doesn't hold the folder doesn't widen the search.
        #expect(found(PadFileFinder().find(query, in: vault.appending(path: "Projects"), within: daily))
            == path(vault.appending(path: "Projects/Plan.md")))
    }

    @Test func lookupSkipsHiddenFoldersAndStopsAtItsBounds() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.write(".obsidian/Plan.md")
        try folder.write("a/b/c/Plan.md")
        let query = try #require(PadFileFinder.Query.note("Plan"))
        #expect(found(PadFileFinder().find(query, in: folder.url)) == path(folder.url.appending(path: "a/b/c/Plan.md")))
        var bounded = PadFileFinder()
        bounded.maximumFolders = 2
        #expect(bounded.find(query, in: folder.url) == .notFound)
    }

    @Test func anUnreadableFolderAsksForAccess() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.write("locked/Plan.md")
        let locked = folder.url.appending(path: "locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let query = try #require(PadFileFinder.Query.note("Plan"))
        #expect(PadFileFinder().find(query, in: locked) == .noAccess)
    }

    // MARK: Reading images

    @Test func localImagesAreReadVerifiedAndClassified() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.write("img/photo.png", data: TestImage.png)
        try folder.write("img/fake.png", data: Data("<html></html>".utf8))
        try folder.write("doc.pdf", data: Data("%PDF-1.4".utf8))
        let resolver = PadReferenceResolver()
        func load(_ target: String, kind: PadFileReference.Kind = .path, folder url: URL? = folder.url) async -> PadReferenceResult {
            await resolver.load(PadFileReference(kind: kind, target: target), folder: url, root: nil)
        }
        guard case .image(let image) = await load("img/photo.png") else { Issue.record("not an image"); return }
        #expect(image.mimeType == "image/png")
        #expect(image.data == TestImage.png)
        #expect(await load("img/fake.png") == .notImage)
        #expect(await load("doc.pdf") == .notImage)
        #expect(await load("img/absent.png") == .missing)
        #expect(await load("photo.png", kind: .wiki) != .missing)
        #expect(await load("absent.png", kind: .wiki) == .missing)
        #expect(await load("Some Note", kind: .wiki) == .notImage)
        #expect(await load("img/photo.png", folder: nil) == .unavailable)
    }

    @Test func anUnreadableImageAsksForItsFolder() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.write("locked/photo.png", data: TestImage.png)
        let locked = folder.url.appending(path: "locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let result = await PadReferenceResolver().load(PadFileReference(kind: .path, target: "locked/photo.png"),
                                                       folder: folder.url, root: nil)
        #expect(result == .needsAccess(folder: folder.url))
        let outside = await PadReferenceResolver().load(PadFileReference(kind: .path, target: locked.path + "/photo.png"),
                                                        folder: nil, root: nil)
        guard case .needsAccess(let asked) = outside else { Issue.record("no access request"); return }
        #expect(asked.standardizedFileURL.path == locked.standardizedFileURL.path)
    }

    @Test func remoteImagesAreVerifiedAndBounded() async throws {
        var resolver = PadReferenceResolver()
        let reference = PadFileReference(kind: .path, target: "https://example.com/photo")
        resolver.fetch = { _ in TestImage.png }
        guard case .image(let image) = await resolver.load(reference, folder: nil, root: nil) else {
            Issue.record("not an image"); return
        }
        #expect(image.mimeType == "image/png")
        resolver.fetch = { _ in Data("<html></html>".utf8) }
        #expect(await resolver.load(reference, folder: nil, root: nil) == .notImage)
        resolver.fetch = { _ in throw PadRemoteImages.Failure.tooLarge }
        #expect(await resolver.load(reference, folder: nil, root: nil) == .tooLarge)
        resolver.fetch = { _ in throw URLError(.notConnectedToInternet) }
        #expect(await resolver.load(reference, folder: nil, root: nil) == .failed(remote: true))
    }

    @Test func presentationsMatchInkKitsFileAdapterContract() {
        let photo = PadFileReference(kind: .path, target: "photo.png", label: "Sunset")
        let pdf = PadFileReference(kind: .wiki, target: "Report.pdf")
        let draft = PadFileReference(kind: .path, target: "photo.png")
        let image = PadImage(data: TestImage.png, mimeType: "image/png", filename: "photo.png")
        func json(_ result: PadReferenceResult, _ reference: PadFileReference) -> NSDictionary {
            PadFilePresentation(result, reference: reference) { _ in "padpad-image://image/x" }.json as NSDictionary
        }
        #expect(json(.image(image), photo) == ["kind": "image", "url": "padpad-image://image/x",
                                              "mimeType": "image/png", "label": "Sunset"])
        #expect(json(.needsAccess(folder: URL(filePath: "/a")), photo)
            == ["kind": "file", "appearance": "placeholder", "layout": "fill", "symbol": "image", "label": "Sunset", "action": "Allow Access…"])
        #expect(json(.notImage, pdf) == ["kind": "file", "appearance": "placeholder", "layout": "fill", "symbol": "file", "label": "Report.pdf"])
        #expect(json(.unavailable, draft) == ["kind": "file", "appearance": "placeholder", "layout": "fill", "symbol": "image", "label": "photo.png"])
        #expect(json(.missing, photo) == ["kind": "missing", "label": "Sunset"])
        #expect(json(.failed(remote: true), photo) == ["kind": "error", "message": "Couldn’t load this image.", "label": "Sunset"])
    }

    // MARK: The editor's image cache

    @Test func theEditorKeepsEachImageOnceUntilItsDocumentReloads() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.write("photo.png", data: TestImage.png)
        let references = PadEditorReferences()
        let fetches = Counter()
        references.context = { (folder.url, nil) }
        references.resolver.fetch = { _ in await fetches.increment(); return TestImage.png }
        let local = PadFileReference(kind: .path, target: "photo.png")
        let remote = PadFileReference(kind: .path, target: "https://example.com/a.png")
        guard case .image(let first, _, _) = await references.presentation(for: local),
              case .image(let again, _, _) = await references.presentation(for: local) else {
            Issue.record("not an image"); return
        }
        #expect(first == again)
        let url = try #require(URL(string: first))
        #expect(url.scheme == PadEditorReferences.scheme)
        #expect(references.image(at: url)?.data == TestImage.png)
        _ = await references.presentation(for: remote)
        _ = try await references.portableImage(for: remote)
        #expect(await fetches.value == 1)
        #expect(try await references.portableImage(for: local).data == TestImage.png)
        references.clear()
        #expect(references.isEmpty)
        #expect(references.image(at: url) == nil)
        _ = await references.presentation(for: remote)
        #expect(await fetches.value == 2)
        await #expect(throws: (any Error).self) {
            try await references.portableImage(for: PadFileReference(kind: .path, target: "absent.png"))
        }
    }

    @Test func imagesCopyAndPrintCantCarryBecomePNG() throws {
        let heic = try #require(TestImage.encoded(as: .heic), "This Mac can't write HEIC")
        #expect(PadImageFile.mimeType(of: heic) == "image/heic")
        let portable = try #require(PadImageFile.portable(PadImage(data: heic, mimeType: "image/heic", filename: "a.heic")))
        #expect(portable.mimeType == "image/png")
        #expect(portable.filename == "a.png")
        #expect(PadImageFile.mimeType(of: portable.data) == "image/png")
    }

    // MARK: Folder access

    @Test func grantsPersistCoverSubfoldersAndReset() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.write("vault/notes/a.md")
        let vault = folder.url.appending(path: "vault")
        let notes = vault.appending(path: "notes")
        let suite = "pad-grants-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = PadFolderAccess(defaults: defaults)
        #expect(access.folder(covering: notes) == nil)
        try access.grant(notes)
        #expect(access.folder(covering: notes.appending(path: "a.md")) != nil)
        #expect(access.folder(covering: vault) == nil)
        // A wider grant replaces the one inside it; a narrower one adds nothing.
        try access.grant(vault)
        #expect(access.folders.count == 1)
        try access.grant(notes)
        #expect(access.folders.count == 1)
        #expect((defaults.array(forKey: PadFolderAccess.bookmarksKey) as? [Data])?.count == 1)
        let restored = PadFolderAccess(defaults: defaults)
        let covering = try #require(restored.folder(covering: notes))
        #expect(covering.resolvingSymlinksInPath().path == vault.resolvingSymlinksInPath().path)
        restored.reset()
        #expect(restored.folders.isEmpty)
        #expect(defaults.object(forKey: PadFolderAccess.bookmarksKey) == nil)
        #expect(PadFolderAccess(defaults: defaults).folders.isEmpty)
        #expect(throws: (any Error).self) { try access.grant(notes.appending(path: "a.md")) }
    }

    @Test func requestingAccessGrantsTheChosenFolder() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let suite = "pad-request-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = PadFolderAccess(defaults: defaults)
        var offered: URL?
        access.chooseFolder = { start, _ in offered = start; return nil }
        #expect(try await access.request(folder.url, in: nil) == nil)
        #expect(offered == folder.url)
        #expect(access.folders.isEmpty)
        access.chooseFolder = { start, _ in start }
        #expect(try await access.request(folder.url, in: nil) == folder.url)
        #expect(access.folder(covering: folder.url) != nil)
    }

    // MARK: Following wiki links

    @Test func wikiLinksOpenTheNearestNoteInItsOwnWindow() async throws {
        let fixture = try ReferenceWorkspace()
        defer { fixture.cleanUp() }
        let source = try fixture.file("notes/today.md", text: "See [[plan]]")
        let plan = try fixture.file("notes/projects/Plan.md", text: "# Plan")
        _ = try fixture.file("notes/projects/deeper/plan.md", text: "# Other plan")
        fixture.workspace.open(source)
        let document = try #require(fixture.workspace.documents.first)
        await document.openWikiLink("plan")
        #expect(fixture.workspace.documents.count == 2)
        #expect(fixture.workspace.documents.last?.url?.resolvingSymlinksInPath() == plan.resolvingSymlinksInPath())
        // Opening it again brings the same document forward.
        await document.openWikiLink("PLAN")
        #expect(fixture.workspace.documents.count == 2)
        // A heading in the same note opens nothing.
        await document.openWikiLink("")
        #expect(fixture.workspace.documents.count == 2)
        #expect(document.error == nil)
    }

    @Test func aMissingNoteOrADraftShowsASmallProblem() async throws {
        let fixture = try ReferenceWorkspace()
        defer { fixture.cleanUp() }
        let source = try fixture.file("today.md", text: "See [[Nowhere]]")
        fixture.workspace.open(source)
        let document = try #require(fixture.workspace.documents.first)
        await document.openWikiLink("Nowhere")
        #expect(document.error == PadReferenceError.noteNotFound("Nowhere").message)
        #expect(document.error?.text == "Couldn’t find “Nowhere”.")
        #expect(document.alert == nil)
        #expect(fixture.workspace.documents.count == 1)
        let pad = fixture.workspace.quickPad
        await pad.openWikiLink("today")
        #expect(pad.error?.text == "Save this draft to open linked notes.")
        #expect(fixture.workspace.documents.count == 1)
    }

    @Test func aGrantRefreshesTheDocumentsItCovers() throws {
        let fixture = try ReferenceWorkspace()
        defer { fixture.cleanUp() }
        let source = try fixture.file("notes/today.md", text: "![a](a.png)")
        fixture.workspace.open(source)
        let document = try #require(fixture.workspace.documents.first)
        #expect(document.referenceFolder?.lastPathComponent == "notes")
        #expect(fixture.workspace.quickPad.referenceFolder == nil)
        // Without a mounted editor there is nothing to refresh, and nothing fails.
        fixture.workspace.referencesBecameReadable(in: fixture.root, for: document)
    }
}

// MARK: - Fixtures

/// Finder results compare by real path, since a temporary folder can be reached through a symbolic link.
private func found(_ result: PadFileFinder.Result) -> String? {
    guard case .found(let url) = result else { return nil }
    return url.resolvingSymlinksInPath().path
}

private func path(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private struct TemporaryFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "pad-references-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func write(_ path: String, data: Data = Data("text".utf8)) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

private enum TestImage {
    /// A one-pixel PNG.
    static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    static func encoded(as type: UTType) -> Data? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

@MainActor
private struct ReferenceWorkspace {
    let root: URL
    let defaults: UserDefaults
    let workspace: PadWorkspace
    private let suite: String

    init() throws {
        suite = "pad-reference-tests-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: "pad.onboardingCompleted")
        defaults.set("md", forKey: "pad.format")
        defaults.set(false, forKey: "pad.saveAutomatically")
        root = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        workspace = PadWorkspace(settings: AppSettings(defaults: defaults), defaults: defaults, presentsWindows: false,
                                 defaultFolder: root, presentAlert: AlertRecorder().present)
    }

    func file(_ path: String, text: String) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }
}
