import Foundation
import Observation

/// The files the quick pad saved or opened, newest first, for the History menu.
/// Each file is an app-scoped security bookmark, so it still opens after a relaunch. Reset App forgets them.
@MainActor
@Observable
final class PadRecentPads {
    struct Entry: Identifiable, Equatable {
        let url: URL
        let date: Date
        fileprivate let bookmark: Data?
        var id: String { PadRecentPads.key(for: url) }
    }

    static let storageKey = "pad.recentPads"
    static let limit = 20

    private(set) var entries: [Entry] = []
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let stored = defaults.array(forKey: Self.storageKey) as? [[String: Any]] ?? []
        var seen = Set<String>()
        for record in stored {
            guard let data = record["bookmark"] as? Data, let date = record["date"] as? Date else { continue }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil,
                                     bookmarkDataIsStale: &stale), Self.exists(url),
                  seen.insert(Self.key(for: url)).inserted else { continue }
            let refreshed = stale ? try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil,
                                                          relativeTo: nil) : nil
            entries.append(Entry(url: url, date: date, bookmark: refreshed ?? data))
        }
        entries = Array(entries.sorted { $0.date > $1.date }.prefix(Self.limit))
        if entries.count != stored.count { persist() }
    }

    /// Puts `url` first, as saved or opened at `date`, and forgets files that are gone.
    func record(_ url: URL, at date: Date = .now) {
        let file = url.standardizedFileURL
        let bookmark = try? file.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        let entry = Entry(url: file, date: date, bookmark: bookmark)
        entries.removeAll { $0.id == entry.id || !Self.exists($0.url) }
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        persist()
    }

    /// Drops the files that no longer exist.
    func prune() {
        let kept = entries.filter { Self.exists($0.url) }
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
            entry.bookmark.map { ["bookmark": $0, "date": entry.date] as [String: Any] }
        }
        if records.isEmpty { defaults.removeObject(forKey: Self.storageKey) }
        else { defaults.set(records, forKey: Self.storageKey) }
    }

    /// Identifies a file whichever way its path is spelled.
    nonisolated static func key(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func exists(_ url: URL) -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return FileManager.default.fileExists(atPath: url.path)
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

    static func time(of date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar,
                                        timeZone: calendar.timeZone))
    }
}

extension PadWorkspace {
    /// The pads History lists for `document`: the files the quick pad saved or opened.
    func historyItems(for document: PadDocument) -> [PadHistoryItem] {
        let current = document.url.map(PadRecentPads.key(for:))
        return recentPads.entries.map { entry in
            PadHistoryItem(id: entry.id, name: entry.url.lastPathComponent, date: entry.date,
                           isCurrent: entry.id == current) { [weak self] in self?.openRecent(entry) }
        }
    }

    /// Opens a recent pad the way opening a file does: in its own window, leaving the quick pad's text alone.
    func openRecent(_ entry: PadRecentPads.Entry) {
        open(entry.url)
        recentPads.prune()
    }
}
