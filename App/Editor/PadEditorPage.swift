import Foundation
import WebKit

/// The editor page, served from the app bundle through the `padpad-editor` scheme. The scheme gives the page a real
/// origin, so WebKit reports its script errors with their message, source and stack. A page loaded from a file URL
/// receives every error as "Script error.", with nothing to tell a harmless warning from a failure.
enum PadEditorPage {
    static let scheme = "padpad-editor"
    static let url = URL(string: "\(scheme)://editor/index.html")!

    /// The `Editor` folder the app build copies the page into, or nil when the bundle has no page.
    static var bundledDirectory: URL? {
        Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Editor")?.deletingLastPathComponent()
    }
}

/// Serves the editor page from its folder. The page is a single file, so every other address is refused.
@MainActor
final class PadEditorPageSchemeHandler: NSObject, WKURLSchemeHandler {
    /// The files the page may load, by path, with their MIME types.
    static let files = ["/index.html": "text/html"]

    private let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.scheme == PadEditorPage.scheme, url.host() == PadEditorPage.url.host(),
              let mimeType = Self.files[url.path()],
              let data = try? Data(contentsOf: directory.appending(path: String(url.path().dropFirst()))) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(URLResponse(url: url, mimeType: mimeType, expectedContentLength: data.count,
                                    textEncodingName: "utf-8"))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// An uncaught error or unhandled rejection in the editor page, as the native error listener reports it.
struct PadPageError: Equatable {
    /// Warnings the browser itself raises that never mean the editor failed. Each arrives with no thrown value.
    /// WebKit reports a ResizeObserver callback that resized what it observes, which happens when cards lay out in
    /// a web view that has no size yet; "loop limit exceeded" is the older wording of the same warning.
    static let harmlessMessages: Set<String> = [
        "ResizeObserver loop completed with undelivered notifications.",
        "ResizeObserver loop limit exceeded",
    ]

    var message: String
    var source = ""
    var line = 0
    var column = 0
    /// Whether a value was thrown or rejected. The browser's own warnings carry none.
    var thrown = true
    /// The thrown value's stack, when it has one.
    var stack: String?

    init(message: String, source: String = "", line: Int = 0, column: Int = 0, thrown: Bool = true,
         stack: String? = nil) {
        self.message = message
        self.source = source
        self.line = line
        self.column = column
        self.thrown = thrown
        self.stack = stack
    }

    init(_ payload: [String: Any]) {
        message = payload["message"] as? String ?? "Unknown error"
        source = payload["source"] as? String ?? ""
        line = payload["line"] as? Int ?? 0
        column = payload["column"] as? Int ?? 0
        thrown = payload["thrown"] as? Bool ?? true
        stack = payload["stack"] as? String
    }

    /// Only an exact browser warning with no thrown value is harmless; everything else, including a script that
    /// throws the same text, still switches the editor off.
    var isHarmless: Bool { !thrown && Self.harmlessMessages.contains(message) }
}
