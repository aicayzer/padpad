import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A path image (`![alt](destination)`) or a named embed (`![[name]]`), as InkKit's `FileAdapter` reports it.
/// PadPad only shows these; it never adds or manages images.
struct PadFileReference: Equatable, Sendable {
    enum Kind: String, Sendable { case path, wiki }

    let kind: Kind
    /// The reference without its fragment. InkKit leaves percent-encoding in a path as written.
    let target: String
    /// The alt text of a path image, or the name of an embed.
    var label: String?

    init(kind: Kind, target: String, label: String? = nil) {
        self.kind = kind
        self.target = target
        self.label = label
    }

    init?(_ message: [String: Any]) {
        guard let kind = (message["kind"] as? String).flatMap(Kind.init(rawValue:)),
              let target = message["target"] as? String else { return nil }
        self.init(kind: kind, target: target, label: message["label"] as? String)
    }

    /// The name a person sees for a file that isn't shown: its alt text, or its file name.
    var displayName: String {
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty { return label }
        let name = (fileName as NSString).lastPathComponent
        return name.isEmpty ? target : name
    }

    /// The file name the reference names, decoded, without a query.
    var fileName: String {
        switch PadReferenceLocation(self, folder: nil) {
        case .remote(let url): url.lastPathComponent
        case .file(let url): url.lastPathComponent
        case .named(let name): (name as NSString).lastPathComponent
        case .unavailable: (PadReferenceLocation.localPath(target) as NSString).lastPathComponent
        }
    }
}

/// Where a file reference points, decided from its text and the document's folder alone.
enum PadReferenceLocation: Equatable, Sendable {
    /// An `http` or `https` address, fetched natively.
    case remote(URL)
    /// A local file, from an absolute path, a `file:` URL or a path relative to the document's folder.
    case file(URL)
    /// A `![[name]]` embed, found by name in the document's folder and the folders inside it.
    case named(String)
    /// A relative path in a draft, which has no folder, or an address PadPad doesn't read.
    case unavailable

    init(_ reference: PadFileReference, folder: URL?) {
        switch reference.kind {
        case .wiki:
            let name = reference.target.trimmingCharacters(in: .whitespaces)
            self = name.isEmpty || folder == nil ? .unavailable : .named(name)
        case .path:
            self = Self.path(reference.target, folder: folder)
        }
    }

    /// Identifies what the location reads, so a document can keep its bytes.
    var key: String? {
        switch self {
        case .remote(let url): url.absoluteString
        case .file(let url): url.path
        case .named(let name): "named:" + name.precomposedStringWithCanonicalMapping.lowercased()
        case .unavailable: nil
        }
    }

    private static func path(_ written: String, folder: URL?) -> Self {
        var text = written.trimmingCharacters(in: .whitespaces)
        // A Markdown destination may be written in angle brackets to hold spaces.
        if text.count >= 2, text.hasPrefix("<"), text.hasSuffix(">") { text = String(text.dropFirst().dropLast()) }
        guard !text.isEmpty else { return .unavailable }
        if let scheme = scheme(of: text) {
            switch scheme {
            case "http", "https":
                guard let url = URL(string: text, encodingInvalidCharacters: true), url.host() != nil else { return .unavailable }
                return .remote(url)
            case "file":
                guard let url = URL(string: text, encodingInvalidCharacters: true), url.isFileURL else { return .unavailable }
                return .file(url.standardizedFileURL)
            default:
                return .unavailable
            }
        }
        let path = localPath(text)
        guard !path.isEmpty, !path.hasPrefix("~") else { return .unavailable }
        if path.hasPrefix("/") { return .file(URL(filePath: path).standardizedFileURL) }
        guard let folder else { return .unavailable }
        return .file(folder.appending(path: path).standardizedFileURL)
    }

    /// A local destination, decoded, without the query a web address could carry.
    static func localPath(_ text: String) -> String {
        let withoutQuery = text.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
        return withoutQuery.removingPercentEncoding ?? withoutQuery
    }

    /// The URL scheme a destination starts with, lowercased. A single letter is a drive, not a scheme.
    private static func scheme(of text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let scheme = text[..<colon]
        guard scheme.count > 1, let first = scheme.first, first.isASCII, first.isLetter,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        return scheme.lowercased()
    }
}

/// The image types PadPad shows, and the bytes it hands to copy and print.
enum PadImageFile {
    /// Extensions of the image types PadPad shows. Anything else is a file PadPad doesn't show.
    static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "tif", "tiff", "heic", "heif"]

    static func isImage(name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// The types WebKit shows. SVG isn't among them, because copy and print can't carry it.
    private static let shownTypes: Set<UTType> = {
        var types: Set<UTType> = [.png, .jpeg, .gif, .webP, .bmp, .tiff, .heic, .heif]
        if let avif = UTType("public.avif") { types.insert(avif) }
        return types
    }()

    /// The types InkKit accepts for copy and print. Other images are converted to PNG first.
    static let portableTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp", "image/avif", "image/bmp", "image/tiff"]

    /// The MIME type of the image `data` holds, read from its header, or nil when it isn't an image PadPad shows.
    static func mimeType(of data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), shownTypes.contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (properties[kCGImagePropertyPixelWidth] as? Int ?? 0) > 0,
              (properties[kCGImagePropertyPixelHeight] as? Int ?? 0) > 0 else { return nil }
        return type.preferredMIMEType
    }

    /// Bytes that copy and print accept: the image itself, or a PNG of it when its type isn't portable.
    static func portable(_ image: PadImage) -> PadImage? {
        if portableTypes.contains(image.mimeType) { return image }
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, picture, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let name = (image.filename as NSString).deletingPathExtension
        return PadImage(data: output as Data, mimeType: "image/png", filename: name.isEmpty ? "" : name + ".png")
    }
}

/// Image bytes PadPad has verified, with their type.
struct PadImage: Equatable, Sendable {
    let data: Data
    let mimeType: String
    let filename: String
}

/// Finds a file by name in a folder and the folders inside it, nearest first, as Obsidian resolves wiki links.
/// The search is bounded, skips hidden folders and packages, and never follows symbolic links.
struct PadFileFinder: Sendable {
    var maximumFolders = 2_000
    var maximumEntries = 50_000

    /// What to look for: a name, in one or more extensions in order of preference, under optional folders.
    struct Query: Equatable, Sendable {
        /// Folder names the file's path must end with, for a target such as `Projects/Plan`.
        let folders: [String]
        let stem: String
        let extensions: [String]

        /// A wiki link's note. A name without a supported extension matches Markdown first, then the other formats.
        static func note(_ target: String) -> Query? {
            var parts = target.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let name = parts.popLast(), !name.isEmpty else { return nil }
            let suffix = (name as NSString).pathExtension.lowercased()
            if PadFormat(rawValue: suffix) != nil {
                return Query(folders: parts, stem: (name as NSString).deletingPathExtension, extensions: [suffix])
            }
            return Query(folders: parts, stem: name, extensions: PadFormat.allCases.map(\.rawValue))
        }

        /// A file named with its extension, such as `photo.png`.
        static func file(_ target: String) -> Query? {
            var parts = target.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let name = parts.popLast(), !name.isEmpty else { return nil }
            let suffix = (name as NSString).pathExtension
            guard !suffix.isEmpty else { return nil }
            return Query(folders: parts, stem: (name as NSString).deletingPathExtension, extensions: [suffix])
        }

        /// Lower ranks are preferred; nil means the file doesn't match.
        fileprivate func rank(of file: URL) -> Int? {
            let name = Self.fold(file.lastPathComponent)
            guard let index = candidates.firstIndex(of: name) else { return nil }
            guard !folders.isEmpty else { return index }
            let parents = file.deletingLastPathComponent().pathComponents.map(Self.fold)
            return parents.reversed().starts(with: folders.reversed().map(Self.fold)) ? index : nil
        }

        private var candidates: [String] { extensions.map { Self.fold(stem + "." + $0) } }

        /// Names compare without case, and with macOS's decomposed file names composed.
        private static func fold(_ text: String) -> String { text.precomposedStringWithCanonicalMapping.lowercased() }
    }

    enum Result: Equatable, Sendable {
        case found(URL)
        case notFound
        /// The document's folder can't be read, because PadPad doesn't have access to it.
        case noAccess
    }

    /// Searches `folder` and the folders inside it. When nothing matches and `root` is a granted folder above it,
    /// the search widens one folder at a time up to `root`, so a nearer match always wins.
    func find(_ query: Query, in folder: URL, within root: URL? = nil) -> Result {
        var budget = (folders: maximumFolders, entries: maximumEntries)
        let start = folder.standardizedFileURL
        switch search(query, from: start, skipping: nil, budget: &budget) {
        case .found(let url): return .found(url)
        case .noAccess: return .noAccess
        case .notFound: break
        }
        guard let root = root?.standardizedFileURL, PadFolderAccess.contains(root, start), !Self.same(root, start) else {
            return .notFound
        }
        var searched = start
        var current = start.deletingLastPathComponent()
        while budget.folders > 0, budget.entries > 0, PadFolderAccess.contains(root, current) {
            if case .found(let url) = search(query, from: current, skipping: searched, budget: &budget) { return .found(url) }
            if Self.same(current, root) { break }
            searched = current
            current = current.deletingLastPathComponent()
        }
        return .notFound
    }

    private func search(_ query: Query, from start: URL, skipping excluded: URL?,
                        budget: inout (folders: Int, entries: Int)) -> Result {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        var level = [start]
        var first = true
        while !level.isEmpty {
            var matches: [(rank: Int, url: URL)] = []
            var next: [URL] = []
            for folder in level where budget.folders > 0 {
                budget.folders -= 1
                let entries: [URL]
                do {
                    entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                          options: [.skipsHiddenFiles])
                } catch {
                    if first && Self.isPermissionError(error) { return .noAccess }
                    continue
                }
                for entry in entries where budget.entries > 0 {
                    budget.entries -= 1
                    let values = try? entry.resourceValues(forKeys: Set(keys))
                    if values?.isSymbolicLink == true { continue }
                    if values?.isDirectory == true {
                        if values?.isPackage != true, !(excluded.map { Self.same($0, entry) } ?? false) { next.append(entry) }
                    } else if let rank = query.rank(of: entry) {
                        matches.append((rank, entry))
                    }
                }
            }
            first = false
            if let best = matches.min(by: { ($0.rank, $0.url.path) < ($1.rank, $1.url.path) }) { return .found(best.url) }
            guard budget.folders > 0, budget.entries > 0 else { break }
            level = next.sorted { $0.path < $1.path }
        }
        return .notFound
    }

    private static func same(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            == rhs.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    }

    static func isPermissionError(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoPermissionError { return true }
        if error.domain == NSPOSIXErrorDomain, [Int(EPERM), Int(EACCES)].contains(error.code) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isPermissionError(underlying) }
        return false
    }

    static func isMissingError(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOENT) || error.code == Int(ENOTDIR) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isMissingError(underlying) }
        return false
    }
}

/// Fetches remote images natively, so the editor's page never reaches the network. Requests carry no cookies,
/// credentials or cache, and stop at a size limit.
enum PadRemoteImages {
    static let maximumBytes = 20 * 1_024 * 1_024

    enum Failure: Error, Equatable { case unavailable, tooLarge }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    static func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw Failure.unavailable }
        if response.expectedContentLength > maximumBytes { throw Failure.tooLarge }
        var data = Data()
        data.reserveCapacity(Int(min(max(response.expectedContentLength, 0), Int64(maximumBytes))))
        for try await byte in bytes {
            data.append(byte)
            if data.count > maximumBytes { throw Failure.tooLarge }
        }
        return data
    }
}

/// What a file reference turned out to be, before PadPad decides how to show it.
enum PadReferenceResult: Equatable, Sendable {
    case image(PadImage)
    /// A local file PadPad needs access to read. `folder` is the one to ask for.
    case needsAccess(folder: URL)
    case missing
    /// A file that isn't an image PadPad shows, such as a PDF or a note.
    case notImage
    /// A relative path in a draft, or an address PadPad doesn't read.
    case unavailable
    case tooLarge
    /// A remote image that couldn't be fetched, or a local one that couldn't be read.
    case failed(remote: Bool)
}

/// Reads the file a reference points at. It holds no state, so tests can drive it with their own folders and fetch.
struct PadReferenceResolver: Sendable {
    static let maximumLocalBytes = 50 * 1_024 * 1_024

    var finder = PadFileFinder()
    var fetch: @Sendable (URL) async throws -> Data = PadRemoteImages.fetch

    /// Finds and reads the image. `folder` is the document's folder, nil for a draft; `root` is a granted folder
    /// above it, which widens the search for a named embed.
    func load(_ reference: PadFileReference, folder: URL?, root: URL?) async -> PadReferenceResult {
        let location = PadReferenceLocation(reference, folder: folder)
        switch location {
        case .unavailable:
            return .unavailable
        case .remote(let url):
            do {
                let data = try await fetch(url)
                guard let type = PadImageFile.mimeType(of: data) else { return .notImage }
                return .image(PadImage(data: data, mimeType: type, filename: url.lastPathComponent))
            } catch PadRemoteImages.Failure.tooLarge {
                return .tooLarge
            } catch {
                return .failed(remote: true)
            }
        case .file(let url):
            guard PadImageFile.isImage(name: url.lastPathComponent) else { return .notImage }
            let accessFolder = folder.flatMap { PadFolderAccess.contains($0, url) ? $0 : nil } ?? url.deletingLastPathComponent()
            return await Self.read(url, accessFolder: accessFolder)
        case .named(let name):
            guard let folder, PadImageFile.isImage(name: name), let query = PadFileFinder.Query.file(name) else { return .notImage }
            let finder = finder
            let found = await Task.detached { finder.find(query, in: folder, within: root) }.value
            switch found {
            case .found(let url): return await Self.read(url, accessFolder: folder)
            case .notFound: return .missing
            case .noAccess: return .needsAccess(folder: folder)
            }
        }
    }

    private static func read(_ url: URL, accessFolder: URL) async -> PadReferenceResult {
        await Task.detached { () -> PadReferenceResult in
            do {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= maximumLocalBytes else { return .tooLarge }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard let type = PadImageFile.mimeType(of: data) else { return .notImage }
                return .image(PadImage(data: data, mimeType: type, filename: url.lastPathComponent))
            } catch where PadFileFinder.isPermissionError(error) {
                return .needsAccess(folder: accessFolder)
            } catch where PadFileFinder.isMissingError(error) {
                return .missing
            } catch {
                return .failed(remote: false)
            }
        }.value
    }
}

/// How a reference is shown, as InkKit's `FilePresentation`. PadPad shows images and quiet placeholders; it never
/// offers to add or manage a file.
enum PadFilePresentation: Equatable {
    case image(url: String, mimeType: String, label: String)
    /// A local image PadPad needs access to show. Its button asks for the folder.
    case needsAccess(label: String)
    case placeholder(label: String, symbol: Symbol)
    case missing(label: String)
    case error(message: String, label: String)

    enum Symbol: String { case image, file }

    static let accessAction = "Allow Access…"

    init(_ result: PadReferenceResult, reference: PadFileReference, url: (PadImage) -> String) {
        let label = reference.displayName
        switch result {
        case .image(let image): self = .image(url: url(image), mimeType: image.mimeType, label: label)
        case .needsAccess: self = .needsAccess(label: label)
        case .missing: self = .missing(label: label)
        case .notImage: self = .placeholder(label: label, symbol: .file)
        case .unavailable: self = .placeholder(label: label, symbol: Self.symbol(for: reference))
        case .tooLarge: self = .error(message: "This image is too large to show.", label: label)
        case .failed(let remote):
            self = .error(message: remote ? "Couldn’t load this image." : "Couldn’t read this image.", label: label)
        }
    }

    /// A path image without an extension is still written as an image; a named embed without one is a note.
    private static func symbol(for reference: PadFileReference) -> Symbol {
        let suffix = (reference.fileName as NSString).pathExtension.lowercased()
        if PadImageFile.extensions.contains(suffix) { return .image }
        return reference.kind == .path && suffix.isEmpty ? .image : .file
    }

    /// The `FilePresentation` object the editor receives.
    var json: [String: Any] {
        switch self {
        case .image(let url, let mimeType, let label):
            ["kind": "image", "url": url, "mimeType": mimeType, "label": label]
        case .needsAccess(let label):
            ["kind": "file", "appearance": "placeholder", "layout": "fill", "symbol": "image", "label": label,
             "action": Self.accessAction]
        case .placeholder(let label, let symbol):
            ["kind": "file", "appearance": "placeholder", "layout": "fill", "symbol": symbol.rawValue, "label": label]
        case .missing(let label):
            ["kind": "missing", "label": label]
        case .error(let message, let label):
            ["kind": "error", "message": message, "label": label]
        }
    }
}
