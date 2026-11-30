import Foundation

/// The text of writes Marfa didn't take, as PadPad showed it in a draft of its own.
struct PadRecoveredDraft: Codable, Equatable, Sendable {
    /// The first of the writes whose text it holds, so showing the same writes again finds the same draft.
    let id: String
    /// Every write whose text it holds, which leave the queue once it is on disk, or once the person saves or
    /// discards it.
    let writes: [String]
    /// The title the writes carried, which names the draft when it isn't the text's first line.
    let title: String?
    let text: String
    /// The draft's format's file extension.
    let format: String
    /// Why Marfa didn't take it, in a sentence that follows "Marfa didn't take this draft."
    let reason: String
    let date: Date

    /// The same draft holding the text the person edited it to.
    func editing(_ text: String, title: String?) -> PadRecoveredDraft {
        PadRecoveredDraft(id: id, writes: writes, title: title, text: text, format: format, reason: reason, date: date)
    }
}

extension PadMessage {
    /// What a draft opened with text Marfa didn't take says, and whether PadPad could keep it on disk.
    static func recoveredDraft(reason: String, kept: Bool) -> PadMessage {
        PadMessage(text: "Marfa didn’t take this draft.",
                   hint: kept ? "\(reason) Save it to keep it."
                       : "\(reason) PadPad couldn’t keep a copy on this Mac. Save it to keep it.")
    }
}

/// Keeps every draft PadPad opened with text Marfa didn't take, one file each, until the person saves it as a file or
/// discards it. Its writes leave the queue only once its file is written, or once the person decides, so a crash or
/// quit never loses the text: at launch every draft kept here opens again. This is not an archive: a draft leaves as
/// soon as the person decides.
@MainActor
final class PadRecoveredDrafts {
    let folder: URL

    nonisolated static var defaultFolder: URL {
        URL.applicationSupportDirectory.appending(path: "Recovered Drafts", directoryHint: .isDirectory)
    }

    init(folder: URL = PadRecoveredDrafts.defaultFolder) {
        self.folder = folder
    }

    /// Writes the draft whole, replacing any earlier file for the same writes.
    func keep(_ draft: PadRecoveredDraft) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(draft).write(to: file(for: draft.id), options: .atomic)
    }

    /// Every draft kept, oldest first. A file that can't be read stays where it is.
    func all() -> [PadRecoveredDraft] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(PadRecoveredDraft.self, from: Data(contentsOf: $0)) }
            .sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    func remove(_ id: String) {
        try? FileManager.default.removeItem(at: file(for: id))
    }

    private func file(for id: String) -> URL {
        let name = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
        return folder.appending(path: "\(name).json", directoryHint: .notDirectory)
    }
}
