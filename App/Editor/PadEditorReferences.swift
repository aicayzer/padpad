import Foundation
import WebKit

/// The images one editor shows, kept until its document reloads or closes. The page reads them through the
/// `padpad-image` scheme, so it never touches the network or the file system, and copy and print reuse the bytes.
@MainActor
final class PadEditorReferences {
    static let scheme = "padpad-image"

    /// The document's folder, nil for a draft, and the granted folder that bounds a widened search.
    var context: @MainActor () -> (folder: URL?, root: URL?) = { (nil, nil) }
    var resolver = PadReferenceResolver()

    private var images: [String: PadImage] = [:]
    private var tokens: [String: String] = [:]
    private var epoch = 0

    var isEmpty: Bool { images.isEmpty }

    /// Resolves a reference for display, reading or fetching it once per document.
    func presentation(for reference: PadFileReference) async -> PadFilePresentation {
        let (result, token) = await load(reference)
        // An image from a document that has since reloaded has no token; the editor discards that answer.
        return PadFilePresentation(result, reference: reference) { _ in "\(Self.scheme)://image/\(token ?? "unavailable")" }
    }

    /// The bytes copy and print need for an image the editor shows.
    func portableImage(for reference: PadFileReference) async throws -> PadImage {
        guard case .image(let image) = await load(reference).result, let portable = PadImageFile.portable(image) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return portable
    }

    /// The image a `padpad-image` URL names, while its document is loaded.
    func image(at url: URL) -> PadImage? {
        guard url.scheme == Self.scheme else { return nil }
        return images[url.lastPathComponent]
    }

    /// Forgets every image, when the document reloads or closes. Requests still running store nothing.
    func clear() {
        epoch += 1
        images = [:]
        tokens = [:]
    }

    private func load(_ reference: PadFileReference) async -> (result: PadReferenceResult, token: String?) {
        let (folder, root) = context()
        let location = PadReferenceLocation(reference, folder: folder)
        if let key = location.key, let token = tokens[key], let image = images[token] { return (.image(image), token) }
        let expected = epoch
        let result = await resolver.load(reference, folder: folder, root: root)
        // Only images are kept, so a reference that needed access resolves afresh after a grant.
        guard case .image(let image) = result, expected == epoch, let key = location.key else { return (result, nil) }
        if let token = tokens[key] { return (result, token) }
        let token = UUID().uuidString
        tokens[key] = token
        images[token] = image
        return (result, token)
    }
}

/// Serves the editor's images to its page.
@MainActor
final class PadImageSchemeHandler: NSObject, WKURLSchemeHandler {
    private let references: PadEditorReferences

    init(references: PadEditorReferences) {
        self.references = references
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let image = references.image(at: url) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(URLResponse(url: url, mimeType: image.mimeType, expectedContentLength: image.data.count,
                                    textEncodingName: nil))
        task.didReceive(image.data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
