import Foundation
import Marfa
import Observation

/// The files the quick pad saved, newest first, for the History menu.
/// Each file is an app-scoped security bookmark, so it still opens after a relaunch. Reset App forgets them.
@MainActor
@Observable
final class PadRecentPads {
    struct Entry: Identifiable, Equatable {
        let url: URL
        let date: Date
        let id: String
        fileprivate let bookmark: Data?

        fileprivate init(url: URL, date: Date, bookmark: Data?) {
            self.url = url
            self.date = date
            self.bookmark = bookmark
            id = PadRecentPads.key(for: url)
        }
    }

    static let storageKey = "pad.recentPads"
    static let limit = 20

    private(set) var entries: [Entry] = []
    @ObservationIgnored private let defaults: UserDefaults

    /// Looks each file up once, at launch. A file on a volume that is not connected stays listed.
    init(defaults: UserDefaults) {
        self.defaults = defaults
        let stored = defaults.array(forKey: Self.storageKey) as? [[String: Any]] ?? []
        var seen = Set<String>()
        var refreshed = false
        for record in stored {
            guard let data = record["bookmark"] as? Data, let date = record["date"] as? Date else { continue }
            var stale = false
            var bookmark = data
            let url: URL
            if let resolved = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutMounting],
                                       relativeTo: nil, bookmarkDataIsStale: &stale) {
                url = resolved
                let accessing = resolved.startAccessingSecurityScopedResource()
                defer { if accessing { resolved.stopAccessingSecurityScopedResource() } }
                if stale, accessing,
                   let fresh = try? resolved.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil,
                                                          relativeTo: nil) {
                    bookmark = fresh
                    refreshed = true
                }
            } else if let path = record["path"] as? String {
                // The bookmark cannot be read now, as when its volume is not connected.
                url = URL(filePath: path)
            } else {
                continue
            }
            guard !Self.isMissing(url), seen.insert(Self.key(for: url)).inserted else { continue }
            entries.append(Entry(url: url, date: date, bookmark: bookmark))
        }
        entries = Array(entries.sorted { $0.date > $1.date }.prefix(Self.limit))
        if refreshed || entries.count != stored.count { persist() }
    }

    /// Puts `url` first, as saved at `date`, in place of the entry with the `previousKey` of a file it was renamed
    /// from. It looks at no other file: a save stays quick.
    func record(_ url: URL, at date: Date = .now, replacing previousKey: String? = nil) {
        let file = url.standardizedFileURL
        let bookmark = try? file.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        let entry = Entry(url: file, date: date, bookmark: bookmark)
        entries.removeAll { $0.id == entry.id || $0.id == previousKey }
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        persist()
    }

    /// Drops the files that were deleted. A file on a volume that is not connected stays.
    func prune() {
        let kept = entries.filter { !Self.isMissing($0.url) }
        guard kept.count != entries.count else { return }
        entries = kept
        persist()
    }

    func reset() {
        entries = []
        defaults.removeObject(forKey: Self.storageKey)
    }

    private func persist() {
        let records = entries.compactMap { entry in
            entry.bookmark.map { ["bookmark": $0, "date": entry.date, "path": entry.url.path] as [String: Any] }
        }
        if records.isEmpty { defaults.removeObject(forKey: Self.storageKey) }
        else { defaults.set(records, forKey: Self.storageKey) }
    }

    /// Identifies a file whichever way its path is spelled.
    nonisolated static func key(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// True when the file is gone from a volume that is connected.
    private static func isMissing(_ url: URL) -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) { return false }
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return true }
        return manager.fileExists(atPath: "/Volumes/" + parts[2])
    }
}

/// One line of the History menu, whatever it comes from.
struct PadHistoryItem: Identifiable {
    let id: String
    let name: String
    let date: Date
    /// The pad the quick pad shows now, which the menu ticks.
    let isCurrent: Bool
    let open: @MainActor () -> Void
    /// Asks to move a note to the Trash. Nil for a file.
    var trash: (@MainActor () -> Void)?
}

/// History items under their day's heading: Today, Yesterday, then the date.
enum PadHistory {
    struct Group: Identifiable {
        let title: String
        let items: [PadHistoryItem]
        var id: String { title }
    }

    static func groups(of items: [PadHistoryItem], now: Date = .now, calendar: Calendar = .current,
                       locale: Locale = .current) -> [Group] {
        var groups: [Group] = []
        for item in items.sorted(by: { $0.date > $1.date }) {
            let title = heading(for: item.date, now: now, calendar: calendar, locale: locale)
            if let last = groups.last, last.title == title {
                groups[groups.count - 1] = Group(title: title, items: last.items + [item])
            } else {
                groups.append(Group(title: title, items: [item]))
            }
        }
        return groups
    }

    static func heading(for date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale, calendar: calendar,
                                               timeZone: calendar.timeZone))
    }

    /// Where the History list sits in a window of `size` whose toolbar is `toolbar` points tall: the right-hand part,
    /// from 60 to 95 percent of the width, from just below the toolbar to at most 80 percent of the height. It never
    /// reaches past the window's right edge.
    static func listFrame(in size: CGSize, toolbar: CGFloat) -> CGRect {
        let left = (size.width * 0.6).rounded()
        let right = min(size.width, (size.width * 0.95).rounded())
        let top = toolbar + 2
        return CGRect(x: left, y: top, width: max(0, right - left), height: max(0, size.height * 0.8 - top))
    }
}

extension PadWorkspace {
    /// The pads History lists for `document`: the files the quick pad saved and, while Save to is Marfa, the newest
    /// notes in Marfa.
    func historyItems(for document: PadDocument) -> [PadHistoryItem] {
        let current = document.url.map(PadRecentPads.key(for:))
        let files = recentPads.entries.map { entry in
            PadHistoryItem(id: entry.id, name: entry.url.lastPathComponent, date: entry.date,
                           isCurrent: entry.id == current) { [weak self] in self?.openRecent(entry) }
        }
        guard marfa.settings.isOn else { return files }
        let shown = document.keepsInMarfa ? document.marfaLink?.itemID : nil
        let notes = marfa.recentNotes.map { note in
            PadHistoryItem(id: "marfa:" + note.id, name: Self.noteName(note), date: note.updatedDate ?? .distantPast,
                           isCurrent: note.id == shown, open: { [weak self] in
                Task { await self?.openNote(note.id) }
            }, trash: { [weak self, weak document] in
                self?.confirmMoveToTrash(note.id, name: Self.noteName(note), in: document?.panel)
            })
        }
        return files + notes
    }

    /// A note's name in History and All Notes: its title, shortened to show, or its first line when it has none.
    nonisolated static func noteName(_ note: Item) -> String {
        if let title = note.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return PadDocument.shownTitle(title)
        }
        let line = (note.body ?? "").split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { PadDocument.shownTitle(String($0)) } ?? "Untitled"
    }

    /// Opens a recent pad the way opening a file does: in its own window, leaving the quick pad's text alone.
    func openRecent(_ entry: PadRecentPads.Entry) {
        open(entry.url)
        recentPads.prune()
    }
}
