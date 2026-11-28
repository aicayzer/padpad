import Foundation
import Testing
import WebKit
@testable import Pad

/// Drives the bundled editor page through the native file bridge. The web view is never put in a window; it gets a
/// window-sized frame, because a zero-sized page lays out cards in ways a window never shows.
@MainActor
@Suite(.serialized) struct ReferenceBridgeTests {
    private static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private func value(_ editor: PadMarkdownEditorController, _ script: String) async throws -> Any? {
        try await editor.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    /// Waits for the page to report a condition, since images resolve and load asynchronously.
    private func eventually(_ editor: PadMarkdownEditorController, _ condition: String) async throws -> Bool {
        for _ in 0..<150 {
            if try await value(editor, "return Boolean(\(condition))") as? Bool == true { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test func imagesShowCopyAndPrintThroughTheNativeScheme() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pad-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.png.write(to: folder.appending(path: "photo.png"))
        let editor = PadMarkdownEditorController()
        editor.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        editor.references.context = { (folder, nil) }
        let png = Self.png
        editor.references.resolver.fetch = { _ in png }
        let source = "![Photo](photo.png)\n\n![Remote](https://example.com/r.png)\n\n![Gone](gone.png)\n\n![[Report.pdf]]\n"
        editor.load(source, documentID: UUID())
        #expect(try await editor.snapshot() == nil)

        let loaded = "document.querySelectorAll('img').length === 2 && "
            + "Array.from(document.querySelectorAll('img')).every(image => image.complete && image.naturalWidth === 1)"
        #expect(try await eventually(editor, loaded))
        let sources = try await value(editor, "return Array.from(document.querySelectorAll('img'), image => image.src)") as? [String]
        #expect(sources?.count == 2)
        #expect(sources?.allSatisfy { $0.hasPrefix(PadEditorReferences.scheme + "://") } == true)
        #expect(try await eventually(editor, "document.querySelector('[data-inkkit-file-kind=\"missing\"]')"))
        #expect(try await eventually(editor, "document.querySelector('[data-inkkit-file-appearance=\"placeholder\"]')"))
        // Showing images leaves the document unchanged.
        #expect(try await editor.snapshot() == nil)

        let clipboard = try await editor.clipboardSnapshot()
        #expect(clipboard.html?.components(separatedBy: "data:image/png;base64,").count == 3)
        #expect(clipboard.html?.contains(PadEditorReferences.scheme) == false)

        let printable = try await value(editor, "return await window.editor.printable(window.editor.snapshot().generation)") as? [String: Any]
        #expect(printable?["snapshotError"] == nil)
        #expect(printable?["assetCount"] as? Int == 2)

        let shown = try #require(sources?.first.flatMap(URL.init(string:)))
        #expect(editor.references.image(at: shown) != nil)
        editor.reload(source, documentID: UUID())
        #expect(editor.references.image(at: shown) == nil)
    }
}
