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
