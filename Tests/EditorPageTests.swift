import Foundation
import Testing
import WebKit
@testable import Pad

/// A scheme request the handlers answer without a page.
@MainActor
private final class SchemeTask: NSObject, @MainActor WKURLSchemeTask {
    let request: URLRequest
    private(set) var response: URLResponse?
    private(set) var data = Data()
    private(set) var finished = false
    private(set) var error: (any Error)?

    init(_ address: String) {
        request = URLRequest(url: URL(string: address)!)
    }

    func didReceive(_ response: URLResponse) { self.response = response }
    func didReceive(_ data: Data) { self.data.append(data) }
    func didFinish() { finished = true }
    func didFailWithError(_ error: any Error) { self.error = error }
}

@MainActor
@Suite(.serialized) struct EditorPageTests {
    private static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private func folder(_ files: [String: String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pad-page-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appending(path: "licenses"), withIntermediateDirectories: true)
        for (path, contents) in files { try Data(contents.utf8).write(to: folder.appending(path: path)) }
        return folder
    }

    private func request(_ handler: some WKURLSchemeHandler, _ address: String) -> SchemeTask {
        let task = SchemeTask(address)
        handler.webView(WKWebView(), start: task)
        return task
    }

    // MARK: Page scheme

    @Test func servesThePageAsUTF8HTML() throws {
        let page = "<!doctype html><p>Café</p>"
        let directory = try folder(["index.html": page])
        defer { try? FileManager.default.removeItem(at: directory) }
        let task = request(PadEditorPageSchemeHandler(directory: directory), PadEditorPage.url.absoluteString)
        #expect(task.error == nil)
        #expect(task.finished)
        #expect(task.data == Data(page.utf8))
        #expect(task.response?.url == PadEditorPage.url)
        #expect(task.response?.mimeType == "text/html")
        #expect(task.response?.textEncodingName == "utf-8")
        #expect(task.response?.expectedContentLength == Int64(Data(page.utf8).count))
    }

    @Test func servesTheBundledPage() throws {
        let directory = try #require(PadEditorPage.bundledDirectory)
        let task = request(PadEditorPageSchemeHandler(directory: directory), PadEditorPage.url.absoluteString)
        #expect(task.finished)
        #expect(task.data == (try Data(contentsOf: directory.appending(path: "index.html"))))
    }

    @Test(arguments: [
        "padpad-editor://editor/editor-version.json",
        "padpad-editor://editor/licenses/LICENSE",
        "padpad-editor://editor/../index.html",
        "padpad-editor://editor/",
        "padpad-editor://editor/index.html/",
        "padpad-editor://other/index.html",
        "padpad-image://editor/index.html",
    ])
    func refusesEveryOtherAddress(_ address: String) throws {
        let directory = try folder(["index.html": "<p>Page</p>", "editor-version.json": "{}", "licenses/LICENSE": "MIT"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let task = request(PadEditorPageSchemeHandler(directory: directory), address)
        #expect((task.error as? URLError)?.code == .fileDoesNotExist)
        #expect(task.response == nil)
        #expect(!task.finished)
    }

    @Test func refusesAPageMissingFromItsFolder() throws {
        let directory = try folder([:])
        defer { try? FileManager.default.removeItem(at: directory) }
        let task = request(PadEditorPageSchemeHandler(directory: directory), PadEditorPage.url.absoluteString)
        #expect((task.error as? URLError)?.code == .fileDoesNotExist)
    }

    // MARK: Image scheme

    @Test func servesOnlyImagesTheDocumentShows() async throws {
        let references = PadEditorReferences()
        let png = Self.png
        references.resolver.fetch = { _ in png }
        let presentation = await references.presentation(for: PadFileReference(kind: .path, target: "https://example.com/a.png"))
        let address = try #require(presentation.json["url"] as? String)
        let handler = PadImageSchemeHandler(references: references)

        let shown = request(handler, address)
        #expect(shown.finished)
        #expect(shown.data == png)
        #expect(shown.response?.mimeType == "image/png")

        let unknown = request(handler, "\(PadEditorReferences.scheme)://image/\(UUID().uuidString)")
        #expect((unknown.error as? URLError)?.code == .fileDoesNotExist)
        references.clear()
        #expect((request(handler, address).error as? URLError)?.code == .fileDoesNotExist)
    }

    // MARK: Page errors

    @Test(arguments: PadPageError.harmlessMessages)
    func browserResizeObserverWarningsAreHarmless(_ message: String) {
        #expect(PadPageError(message: message, thrown: false).isHarmless)
        #expect(PadPageError(["type": "error", "message": message, "thrown": false, "stack": NSNull()]).isHarmless)
    }

    @Test func everythingElseIsFatal() {
        // A script that throws the warning's text is a real failure.
        #expect(!PadPageError(message: "ResizeObserver loop limit exceeded", thrown: true).isHarmless)
        #expect(!PadPageError(message: "ResizeObserver loop limit exceeded.", thrown: false).isHarmless)
        #expect(!PadPageError(message: "Error: ResizeObserver loop limit exceeded", thrown: false).isHarmless)
        #expect(!PadPageError(message: "Script error.", thrown: false).isHarmless)
        #expect(!PadPageError(message: "TypeError: undefined is not an object", thrown: true).isHarmless)
        // A report that doesn't say whether something was thrown counts as thrown.
        #expect(!PadPageError(["message": "ResizeObserver loop limit exceeded"]).isHarmless)
        #expect(PadPageError([:]).message == "Unknown error")
    }

    @Test func readsTheReportedFields() {
        let error = PadPageError(["message": "Error: Boom", "source": PadEditorPage.url.absoluteString, "line": 3,
                                  "column": 9, "thrown": true, "stack": "@padpad-editor://editor/index.html:3:9"])
        #expect(error == PadPageError(message: "Error: Boom", source: PadEditorPage.url.absoluteString, line: 3,
                                      column: 9, thrown: true, stack: "@padpad-editor://editor/index.html:3:9"))
    }

    // MARK: Loaded page

    /// A headless editor, never put in a window, with a window-sized frame.
    private func editor() async throws -> (PadMarkdownEditorController, ErrorLog) {
        let editor = PadMarkdownEditorController()
        editor.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let log = ErrorLog()
        editor.onError = { log.errors.append($0) }
        editor.load("Text\n", documentID: UUID())
        #expect(try await editor.snapshot() == nil)
        return (editor, log)
    }

    private func value(_ editor: PadMarkdownEditorController, _ script: String) async throws -> Any? {
        try await editor.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    /// Runs source as an inline script of the page, as the bundle's own code runs.
    private func runInPage(_ editor: PadMarkdownEditorController, _ source: String) async throws {
        _ = try await editor.webView.callAsyncJavaScript("""
            const script = document.createElement('script');
            script.textContent = source;
            document.head.append(script);
            """, arguments: ["source": source], in: nil, contentWorld: .page)
    }

    @Test func pageHasTheSchemeOriginAndASecureContext() async throws {
        let (editor, log) = try await editor()
        #expect(try await value(editor, "return location.href") as? String == PadEditorPage.url.absoluteString)
        #expect(try await value(editor, "return window.isSecureContext") as? Bool == true)
        // The clipboard bridge names its requests with `crypto.randomUUID`, which needs a secure context.
        #expect(try await value(editor, "return typeof crypto.randomUUID()") as? String == "string")
        #expect(log.errors.isEmpty)
    }

    @Test func aThrownPageErrorArrivesWithItsMessageAndSwitchesTheEditorOff() async throws {
        let (editor, log) = try await editor()
        try await runInPage(editor, """
            window.reported = new Promise(resolve => addEventListener('error', event => resolve({
              message: event.message, source: event.filename, stack: String(event.error?.stack ?? '')
            }), {once: true}));
            setTimeout(() => { throw new Error('Probe failure') });
            """)
        let reported = try await value(editor, "return await window.reported") as? [String: Any]
        #expect((reported?["message"] as? String)?.contains("Probe failure") == true)
        #expect(reported?["source"] as? String == PadEditorPage.url.absoluteString)
        #expect((reported?["stack"] as? String)?.isEmpty == false)

        for _ in 0..<50 where log.errors.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        guard case .script(let message) = log.errors.first as? PadMarkdownEditorError else {
            Issue.record("Expected a script error, got \(log.errors)")
            return
        }
        #expect(message.contains("Probe failure"))
        #expect(message != "Script error.")
        #expect(!editor.isReady)
    }

    @Test func aResizeObserverLoopLeavesTheEditorOn() async throws {
        let (editor, log) = try await editor()
        // An observer that resizes what it observes on every notification makes WebKit report its loop warning.
        try await runInPage(editor, """
            window.reported = new Promise(resolve => addEventListener('error', event => resolve({
              message: event.message, thrown: event.error != null
            }), {once: true}));
            const box = document.createElement('div');
            box.style.height = '1px';
            document.body.append(box);
            new ResizeObserver(() => { box.style.height = `${box.offsetHeight + 1}px` }).observe(box);
            """)
        let reported = try await value(editor, """
            return await Promise.race([window.reported, new Promise(resolve => setTimeout(() => resolve(null), 3000))])
            """) as? [String: Any]
        let message = try #require(reported?["message"] as? String, "WebKit reported no ResizeObserver warning")
        let warning = PadPageError(message: message, thrown: reported?["thrown"] as? Bool ?? true)
        #expect(warning.isHarmless)

        try await Task.sleep(for: .milliseconds(100))
        #expect(log.errors.isEmpty)
        #expect(editor.isReady)
        #expect(try await editor.snapshot() == nil)
    }
}

@MainActor
private final class ErrorLog {
    var errors: [any Error] = []
}
