import AppKit
import SwiftUI
import Marfa
import Testing
@testable import Pad

@MainActor
@Suite struct SettingsTests {
    @Test func errorColorUsesTheSpecifiedLightAndDarkValues() throws {
        let color = try #require(NSColor(named: "ErrorColor"))
        for (name, expected) in [(NSAppearance.Name.aqua, [255.0, 59.0, 48.0]),
                                 (NSAppearance.Name.darkAqua, [255.0, 69.0, 58.0])] {
            let appearance = try #require(NSAppearance(named: name))
            var components: [Double] = []
            appearance.performAsCurrentDrawingAppearance {
                if let resolved = color.usingColorSpace(.sRGB) {
                    components = [resolved.redComponent, resolved.greenComponent, resolved.blueComponent]
                        .map { Double($0) * 255 }
                }
            }
            #expect(components.count == 3)
            for (actual, target) in zip(components, expected) { #expect(abs(actual - target) < 0.01) }
        }
    }

    @Test func freshSettingsUsePadDefaults() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.showFormatToggle)
        #expect(settings.showInDock)
        #expect(settings.menuBarItem)
        #expect(settings.menuBarIcon == .mark)
        #expect(settings.accent == .standard)
        #expect(settings.customAccent == "BEBAFC")
    }

    @Test func formatSwitchVisibilityPersistsIndependently() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("txt", forKey: "pad.format")
        let settings = AppSettings(defaults: defaults)
        settings.showFormatToggle = false
        #expect(!AppSettings(defaults: defaults).showFormatToggle)
        #expect(defaults.string(forKey: "pad.format") == "txt")
        settings.showFormatToggle = true
        #expect(AppSettings(defaults: defaults).showFormatToggle)
    }

    @Test func appearancePreferencesPersistIndependently() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let otherSuite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let other = UserDefaults(suiteName: otherSuite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            other.removePersistentDomain(forName: otherSuite)
        }
        let settings = AppSettings(defaults: defaults)
        settings.menuBarItem = false
        settings.menuBarIcon = .compose
        settings.accent = .custom
        settings.setCustomAccent(Color(red: 0.2, green: 0.4, blue: 0.6))
        let restored = AppSettings(defaults: defaults)
        #expect(!restored.menuBarItem)
        #expect(restored.menuBarIcon == .compose)
        #expect(restored.accent == .custom)
        #expect(restored.customAccent == "336699")
        let isolated = AppSettings(defaults: other)
        #expect(isolated.menuBarItem)
        #expect(isolated.accent == .standard)
    }

    @Test(arguments: [AppAccess.dock, .menuBar, .both, .hidden])
    func accessPreservesExistingVisibilityPreferences(_ access: AppAccess) {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(access.showInDock, forKey: "showInDock")
        defaults.set(access.menuBarItem, forKey: "menuBarItem")

        let settings = AppSettings(defaults: defaults)

        #expect(settings.access == access)
        #expect(defaults.bool(forKey: "showInDock") == access.showInDock)
        #expect(defaults.bool(forKey: "menuBarItem") == access.menuBarItem)
        #expect(AppAccess.visibleChoices.contains(.hidden))
    }

    @Test func onlyTheAppsOwnSettingsChangeTheDockMembership() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // A test host launches as a UI element; settings that tests create must never add it to the Dock.
        let hostPolicy = NSApp.activationPolicy()
        let settings = AppSettings(defaults: defaults)
        #expect(!settings.ownsActivationPolicy)
        #expect(settings.requiredActivationPolicy == .regular)

        let steps: [(AppSettings) -> Void] = [
            { $0.setAccess(.menuBar) }, { $0.hasFileWindows = true }, { $0.hasFileWindows = false },
            { $0.setAccess(.dock) }, { $0.applyActivationPolicy() }
        ]
        let required: [NSApplication.ActivationPolicy] = [.accessory, .regular, .accessory, .regular, .regular]
        for (step, policy) in zip(steps, required) {
            step(settings)
            #expect(settings.requiredActivationPolicy == policy)
            #expect(NSApp.activationPolicy() == hostPolicy)
        }
        #expect(settings.activationPolicyError == nil)
    }

    @Test func hiddenAccessPersistsWithoutShortcut() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)

        settings.setAccess(.hidden)

        #expect(settings.access == .hidden)
        #expect(AppSettings(defaults: defaults).access == .hidden)
        #expect(!defaults.bool(forKey: "showInDock"))
        #expect(!defaults.bool(forKey: "menuBarItem"))
    }

    @Test func widthPresetsAndExplicitCustomChoicePersist() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.textColumnWidthChoice == .standard)
        settings.textColumnWidthChoice = .wide
        #expect(settings.readingWidth == 920)
        #expect(AppSettings(defaults: defaults).textColumnWidthChoice == .wide)
        settings.textColumnWidthChoice = .custom
        settings.textColumnWidth = 740
        let restored = AppSettings(defaults: defaults)
        #expect(restored.textColumnWidthChoice == .custom)
        #expect(restored.readingWidth == 740)
        restored.limitTextWidth = false
        #expect(restored.readingWidth == nil)
        #expect(restored.textColumnWidthChoice == .custom)
    }

    @Test func existingCustomWidthIsPreservedAndSizeResetIsScoped() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(680.0, forKey: "textColumnWidth")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.textColumnWidthChoice == .custom)
        #expect(settings.readingWidth == 680)
        settings.quickPadWidth = 900
        settings.fileWindowHeight = 1000
        settings.restoreQuickPadSize()
        #expect(settings.quickPadWidth == 740)
        #expect(settings.quickPadHeight == 480)
        #expect(settings.fileWindowHeight == 1000)
        #expect(settings.readingWidth == 680)
        settings.restoreFileWindowSize()
        #expect(settings.fileWindowHeight == 860)
        settings.restoreEditorDefaults()
        #expect(AppSettings(defaults: defaults).textColumnWidthChoice == .standard)
        #expect(settings.readingWidth == 740)
    }

    @Test func systemAccentUsesMacOSColor() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.accent = .system
        #expect(settings.accentColor == Color(nsColor: .controlAccentColor))
    }

    @Test func draftsMenuIsTheAutomaticSavingSettingAsAChoice() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let drafts = PadDraftSettings(defaults: defaults)
        #expect(drafts.keeping == .untilCleared)
        #expect(PadDraftKeeping.untilCleared.title == "Keep until cleared")
        #expect(PadDraftKeeping.folder.title == "Folder")
        drafts.keeping = .folder
        #expect(drafts.saveAutomatically)
        #expect(defaults.bool(forKey: "pad.saveAutomatically"))
        #expect(PadDraftSettings(defaults: defaults).keeping == .folder)
        drafts.keeping = .untilCleared
        #expect(!drafts.saveAutomatically)
        #expect(!defaults.bool(forKey: "pad.saveAutomatically"))
    }

    /// The defaults are today's behavior: Save to This Mac, so nothing leaves the Mac.
    @Test func saveToDefaultsToThisMacAndPersistsAndResets() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let marfa = PadMarfaSettings(defaults: defaults)
        #expect(marfa.saveTo == .thisMac)
        #expect(!marfa.isOn)
        #expect(marfa.saved == .library)
        #expect(marfa.drafts == .untilCleared)
        #expect(marfa.type == "core.note")
        #expect(marfa.tags.isEmpty)
        #expect(marfa.properties.isEmpty)
        #expect(marfa.draftTier == nil)
        #expect(PadSaveDestination.allCases == [.thisMac, .marfa])
        #expect(PadSaveDestination.thisMac.title == "This Mac")
        #expect(!PadSaveDestination.thisMac.convertsRichText)
        #expect(PadSaveDestination.marfa.convertsRichText)
        #expect(PadMarfaDrafts.allCases.map(\.title) == ["Keep until cleared", "Feed", "Library"])
        #expect(PadMarfaPlace.allCases.map(\.title) == ["Library", "Feed"])

        marfa.saveTo = .marfa
        marfa.saved = .feed
        marfa.drafts = .library
        #expect(defaults.string(forKey: "pad.saveDestination") == "marfa")
        let reread = PadMarfaSettings(defaults: defaults)
        #expect(reread.saveTo == .marfa)
        #expect(reread.saved == .feed)
        #expect(reread.drafts == .library)
        #expect(reread.draftTier == .library)
        #expect(reread.savedTarget.tier == .feed)

        defaults.set("somewhereRemoved", forKey: "pad.saveDestination")
        #expect(PadMarfaSettings(defaults: defaults).saveTo == .thisMac)
        marfa.reset()
        #expect(marfa.saveTo == .thisMac)
        #expect(marfa.saved == .library)
        #expect(marfa.drafts == .untilCleared)
    }

    @Test func eachSaveTakesOneTargetWithThePlaceTypeTagsAndProperties() throws {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let marfa = PadMarfaSettings(defaults: defaults)
        marfa.saveTo = .marfa
        marfa.saved = .library
        marfa.drafts = .feed
        marfa.setType("acme.journal")
        marfa.setTags(["inbox"])
        marfa.setProperties(["mood": "calm"])
        #expect(marfa.savedTarget == PadMarfaTarget(tier: .library, type: "acme.journal", tags: ["inbox"],
                                                    properties: ["mood": "calm"]))
        #expect(marfa.draftTarget == PadMarfaTarget(tier: .feed, type: "acme.journal", tags: ["inbox"],
                                                    properties: ["mood": "calm"]))
        marfa.drafts = .untilCleared
        #expect(marfa.draftTarget == nil)
        marfa.saveTo = .thisMac
        marfa.drafts = .feed
        #expect(marfa.draftTarget == nil)
        let reread = PadMarfaSettings(defaults: defaults)
        #expect(reread.type == "acme.journal")
        #expect(reread.properties["mood"]?.string == "calm")
    }

    @Test func draftsFooterSaysWhereDraftsGo() {
        let suite = "pad-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let drafts = PadDraftSettings(defaults: defaults)
        let marfa = PadMarfaSettings(defaults: defaults)
        #expect(SettingsView.draftExplanation(drafts: drafts, marfa: marfa)
            == "Unsaved drafts clear 30 minutes after you close PadPad.")
        drafts.keeping = .folder
        #expect(SettingsView.draftExplanation(drafts: drafts, marfa: marfa)
            == "PadPad saves drafts when you close it, and starts a new one 30 minutes later.")
        marfa.saveTo = .marfa
        #expect(SettingsView.draftExplanation(drafts: drafts, marfa: marfa)
            == "Unsaved drafts clear 30 minutes after you close PadPad.")
        marfa.drafts = .feed
        #expect(SettingsView.draftExplanation(drafts: drafts, marfa: marfa) == "Cleared drafts stay in your Marfa feed.")
    }

    @Test func propertiesSheetRowsReadAndWriteTheProperties() throws {
        var rows = PadMarfaPropertyRows(try JSONObject(json: #"{"mood": "calm", "rating": 4, "done": false}"#))
        #expect(rows.rows.map(\.name) == ["mood", "rating", "done"])
        #expect(rows.rows.map(\.value) == ["calm", "4", "false"])
        #expect(rows.object == (try JSONObject(json: #"{"mood": "calm", "rating": 4, "done": false}"#)))
        #expect(PadMarfaPropertyRows.summary(of: rows.object) == "3 properties")

        let added = rows.add()
        #expect(rows.canSave)
        #expect(rows.object.count == 3, "an empty row is left out")
        let index = try #require(rows.rows.firstIndex { $0.id == added })
        rows.rows[index].value = "orphan"
        #expect(rows.hasUnnamedValue)
        #expect(!rows.canSave)
        rows.rows[index].name = " mood "
        #expect(rows.duplicateNames == ["mood"])
        #expect(!rows.canSave)
        rows.rows[index].name = "project"
        rows.rows[index].value = "alpha"
        #expect(rows.canSave)
        #expect(rows.object["project"] == .string("alpha"))

        rows.rows[1].value = "5"
        #expect(rows.object["rating"] == .integer(5))
        rows.rows[0].value = "[\"a\", \"b\"]"
        #expect(rows.object["mood"] == .array(["a", "b"]))

        rows.remove(added)
        #expect(rows.object["project"] == nil)
        #expect(PadMarfaPropertyRows.summary(of: [:]) == "None")
        #expect(PadMarfaPropertyRows.summary(of: ["a": "b"]) == "1 property")
    }
}
