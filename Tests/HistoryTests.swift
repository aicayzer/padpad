import AppKit
import Foundation
import Testing
@testable import Pad

@MainActor
@Suite struct HistoryTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let locale = Locale(identifier: "en_US")

    private func now() -> Date { Date(timeIntervalSince1970: 1_790_113_017) }
    private func ago(_ days: Int, hours: Int = 0) -> Date {
        calendar.date(byAdding: .hour, value: -hours, to: calendar.date(byAdding: .day, value: -days, to: now())!)!
    }

    // MARK: Recent pads

    @Test func recordingPutsTheNewestFirstAndKeepsOneEntryPerFile() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let first = try fixture.file("first.md")
        let second = try fixture.file("second.md")
        fixture.recent.record(first, at: now().addingTimeInterval(-60))
        fixture.recent.record(second, at: now())
        #expect(fixture.recent.entries.map(\.url.lastPathComponent) == ["second.md", "first.md"])
        fixture.recent.record(first, at: now().addingTimeInterval(60))
        #expect(fixture.recent.entries.map(\.url.lastPathComponent) == ["first.md", "second.md"])
        #expect(fixture.recent.entries[0].date == now().addingTimeInterval(60))
    }

    @Test func aliasesOfOneFileShareOneEntry() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let original = try fixture.file("original.md")
        let alias = fixture.root.appending(path: "alias.md")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: original)
        fixture.recent.record(original)
        fixture.recent.record(alias)
        #expect(fixture.recent.entries.count == 1)
    }

    @Test func historyKeepsTheNewestTwenty() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        for index in 0..<25 {
            fixture.recent.record(try fixture.file("pad-\(index).md"), at: now().addingTimeInterval(Double(index)))
        }
        #expect(fixture.recent.entries.count == PadRecentPads.limit)
        #expect(PadRecentPads.limit == 20)
        #expect(fixture.recent.entries.first?.url.lastPathComponent == "pad-24.md")
        #expect(fixture.recent.entries.last?.url.lastPathComponent == "pad-5.md")
    }

    @Test func missingFilesDropOutWhenPrunedAndWhenRecording() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let kept = try fixture.file("kept.md")
        let gone = try fixture.file("gone.md")
        let later = try fixture.file("later.md")
        fixture.recent.record(kept, at: now())
        fixture.recent.record(gone, at: now().addingTimeInterval(1))
        try FileManager.default.removeItem(at: gone)
        fixture.recent.prune()
        #expect(fixture.recent.entries.map(\.url.lastPathComponent) == ["kept.md"])
        let removedAfter = try fixture.file("removed-after.md")
        fixture.recent.record(removedAfter, at: now().addingTimeInterval(2))
        try FileManager.default.removeItem(at: removedAfter)
        fixture.recent.record(later, at: now().addingTimeInterval(3))
        #expect(fixture.recent.entries.map(\.url.lastPathComponent) == ["later.md", "kept.md"])
    }

    @Test func historySurvivesARelaunchAndDropsFilesDeletedMeanwhile() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let kept = try fixture.file("kept.md")
        let gone = try fixture.file("gone.md")
        fixture.recent.record(kept, at: now())
        fixture.recent.record(gone, at: now().addingTimeInterval(5))
        try FileManager.default.removeItem(at: gone)
        let relaunched = PadRecentPads(defaults: fixture.defaults)
        #expect(relaunched.entries.map(\.url.lastPathComponent) == ["kept.md"])
        #expect(relaunched.entries.first?.date == now())
    }

    @Test func resetForgetsEveryEntryAndTheStoredList() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        fixture.recent.record(try fixture.file("one.md"))
        #expect(fixture.defaults.object(forKey: PadRecentPads.storageKey) != nil)
        fixture.recent.reset()
        #expect(fixture.recent.entries.isEmpty)
        #expect(fixture.defaults.object(forKey: PadRecentPads.storageKey) == nil)
        #expect(PadRecentPads(defaults: fixture.defaults).entries.isEmpty)
    }

    // MARK: Menu grouping

    @Test func groupsAreTodayYesterdayThenDates() {
        func item(_ name: String, _ date: Date) -> PadHistoryItem {
            PadHistoryItem(id: name, name: name, date: date, isCurrent: false, open: {})
        }
        let items = [
            item("old.md", ago(9)), item("today-early.md", ago(0, hours: 3)), item("yesterday.md", ago(1)),
            item("today-late.md", now()), item("older.md", ago(9, hours: 2))
        ]
        let groups = PadHistory.groups(of: items, now: now(), calendar: calendar, locale: locale)
        #expect(groups.map(\.title).prefix(2) == ["Today", "Yesterday"])
        #expect(groups[0].items.map(\.name) == ["today-late.md", "today-early.md"])
        #expect(groups[1].items.map(\.name) == ["yesterday.md"])
        #expect(groups.count == 3)
        #expect(groups[2].title == ago(9).formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale,
                                                                     calendar: calendar, timeZone: calendar.timeZone)))
        #expect(groups[2].items.map(\.name) == ["old.md", "older.md"])
        #expect(PadHistory.groups(of: [], now: now(), calendar: calendar, locale: locale).isEmpty)
    }

    @Test func timesReadInTheReadersFormat() {
        let noon = calendar.date(from: DateComponents(year: 2026, month: 5, day: 4, hour: 13, minute: 5))!
        #expect(PadHistory.time(of: noon, calendar: calendar, locale: locale).contains("1:05"))
    }

    // MARK: The quick pad and its history

    @Test func savingTheQuickPadRecordsItAndTicksItInTheMenu() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let pad = fixture.workspace.quickPad
        #expect(fixture.workspace.historyItems(for: pad).isEmpty)
        pad.text = "Remember this"
        pad.save()
        let url = try #require(pad.url)
        let items = fixture.workspace.historyItems(for: pad)
        #expect(items.count == 1)
        #expect(items[0].name == url.lastPathComponent)
        #expect(items[0].isCurrent)
    }

    @Test func renamingAndSavingAsKeepTheHistoryPointingAtTheCurrentFile() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let pad = fixture.workspace.quickPad
        pad.text = "Rename me"
        pad.save()
        #expect(pad.rename(to: "Renamed"))
        let items = fixture.workspace.historyItems(for: pad)
        #expect(items.map(\.name) == ["Renamed.md"])
        #expect(items[0].isCurrent)
    }

    @Test func openingAFileIntoTheQuickPadRecordsItButAFileWindowDoesNot() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let pad = fixture.workspace.quickPad
        let windowFile = try fixture.file("window.md", text: "# Window")
        fixture.workspace.open(windowFile)
        #expect(fixture.workspace.documents.count == 1)
        #expect(fixture.workspace.recentPads.entries.isEmpty)
        let padFile = try fixture.file("pad.md", text: "# Pad")
        #expect(pad.openDocument(padFile))
        #expect(pad.url?.lastPathComponent == "pad.md")
        #expect(fixture.workspace.recentPads.entries.map(\.url.lastPathComponent) == ["pad.md"])
        // Saving from a file window never reaches the quick pad's history.
        let document = try #require(fixture.workspace.documents.first)
        document.text = "# Window edited"
        document.save()
        #expect(fixture.workspace.recentPads.entries.map(\.url.lastPathComponent) == ["pad.md"])
    }

    @Test func choosingARecentPadOpensItInItsOwnWindowAndLeavesTheQuickPadAlone() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let pad = fixture.workspace.quickPad
        let older = try fixture.file("older.md", text: "Older text")
        fixture.workspace.recentPads.record(older)
        pad.text = "Unsaved thought"
        let item = try #require(fixture.workspace.historyItems(for: pad).first)
        #expect(!item.isCurrent)
        item.open()
        #expect(fixture.workspace.documents.count == 1)
        #expect(fixture.workspace.documents[0].url?.lastPathComponent == "older.md")
        #expect(fixture.workspace.documents[0].text == "Older text")
        #expect(pad.text == "Unsaved thought")
        #expect(pad.url == nil)
        // Opening the same entry again shows the same window, not a second one.
        item.open()
        #expect(fixture.workspace.documents.count == 1)
    }

    @Test func choosingAFileThatWasDeletedDropsItAndOpensNothing() throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let pad = fixture.workspace.quickPad
        let gone = try fixture.file("gone.md", text: "Gone")
        fixture.workspace.recentPads.record(gone)
        let item = try #require(fixture.workspace.historyItems(for: pad).first)
        try FileManager.default.removeItem(at: gone)
        item.open()
        #expect(fixture.workspace.documents.isEmpty)
        #expect(fixture.workspace.recentPads.entries.isEmpty)
        #expect(pad.url == nil)
    }

    @Test func resetAppForgetsHistory() async throws {
        let fixture = try HistoryFixture()
        defer { fixture.cleanUp() }
        let pad = fixture.workspace.quickPad
        pad.text = "To forget"
        pad.save()
        #expect(!fixture.workspace.recentPads.entries.isEmpty)
        await fixture.workspace.resetApp()
        #expect(fixture.workspace.recentPads.entries.isEmpty)
        #expect(fixture.defaults.object(forKey: PadRecentPads.storageKey) == nil)
    }

    // MARK: Share menu

    @Test func shareMenuLeadsWithSaveAsWhenOffered() throws {
        var chosen = 0
        let delegate = PadSharePickerDelegate(saveAs: { chosen += 1 }, onDismiss: {})
        let picker = NSSharingServicePicker(items: [URL(filePath: "/tmp/example.md")])
        let services = delegate.sharingServicePicker(picker, sharingServicesForItems: [], proposedSharingServices: [])
        #expect(services.map(\.title) == ["Save As…"])
        services.first?.perform(withItems: [])
        #expect(chosen == 1)
    }

    @Test func shareMenuLeavesSaveAsOutWhenNotOffered() {
        let delegate = PadSharePickerDelegate(saveAs: nil, onDismiss: {})
        let picker = NSSharingServicePicker(items: [URL(filePath: "/tmp/example.md")])
        #expect(delegate.sharingServicePicker(picker, sharingServicesForItems: [], proposedSharingServices: []).isEmpty)
    }
}

@MainActor
private struct HistoryFixture {
    let root: URL
    let defaults: UserDefaults
    let workspace: PadWorkspace
    let recent: PadRecentPads
    let alerts = AlertRecorder()
    private let suite: String

    init() throws {
        suite = "pad-history-tests-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: "pad.onboardingCompleted")
        defaults.set("md", forKey: "pad.format")
        root = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        workspace = PadWorkspace(settings: AppSettings(defaults: defaults), defaults: defaults, presentsWindows: false,
                                 defaultFolder: root, presentAlert: alerts.present)
        recent = workspace.recentPads
    }

    @discardableResult
    func file(_ name: String, text: String = "Text") throws -> URL {
        let url = root.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }
}
