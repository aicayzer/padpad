import AppKit
import XCTest

@MainActor
final class ToolbarRefinementUITests: PadUITestCase {
    func testSettingsGroupFormatsDraftsAndEditorControls() {
        let app = launchPad(format: "txt", appearance: "light")
        defer { app.terminate() }
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 10))
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows["com_apple_SwiftUI_Settings_window"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.toolbars.buttons["Editor"].click()
        XCTAssertTrue(settings.staticTexts["Formats"].exists)
        XCTAssertTrue(settings.popUpButtons["enabledFormats"].exists)
        XCTAssertTrue(settings.switches["showFormatToggle"].exists)
        XCTAssertLessThan(settings.popUpButtons["enabledFormats"].frame.minY,
                          settings.popUpButtons["defaultFormat"].frame.minY)
        XCTAssertLessThan(settings.popUpButtons["defaultFormat"].frame.minY,
                          settings.switches["showFormatToggle"].frame.minY)
        attach(settings.screenshot(), name: "Editor text and format settings")
        settings.toolbars.buttons["Files"].click()
        XCTAssertFalse(settings.popUpButtons["enabledFormats"].exists)
        XCTAssertFalse(settings.popUpButtons["defaultFormat"].exists)
        XCTAssertTrue(settings.popUpButtons["saveDestination"].exists)
        XCTAssertLessThan(settings.popUpButtons["saveDestination"].frame.minY,
                          settings.popUpButtons["draftKeeping"].frame.minY)
        XCTAssertLessThan(settings.popUpButtons["draftKeeping"].frame.minY,
                          settings.popUpButtons["draftLifetime"].frame.minY)
        // This Mac is the default: the folder and Copy path show, and no Marfa notes settings.
        XCTAssertEqual(settings.popUpButtons["saveDestination"].value as? String, "This Mac")
        XCTAssertTrue(settings.buttons["chooseSaveFolder"].exists)
        XCTAssertTrue(settings.switches["copyPathAfterSaving"].exists)
        XCTAssertFalse(settings.popUpButtons["marfaType"].exists)
        XCTAssertFalse(settings.popUpButtons["marfaSaved"].exists)
        XCTAssertFalse(settings.buttons["viewTrash"].exists)
        XCTAssertTrue(settings.staticTexts["Unsaved drafts clear 30 minutes after you close PadPad."].exists)
        attach(settings.screenshot(), name: "Files saving, drafts and names")
        // Choosing Marfa… signed out opens Sign In, and Cancel keeps This Mac.
        settings.popUpButtons["saveDestination"].click()
        settings.menuItems["Marfa…"].click()
        let signIn = settings.sheets.firstMatch
        XCTAssertTrue(signIn.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(signIn.staticTexts["Sign In to Marfa"].exists)
        XCTAssertTrue(signIn.textFields["marfaAddress"].exists)
        XCTAssertTrue(signIn.buttons["marfaSignInWithCode"].exists)
        attach(settings.screenshot(), name: "Sign In to Marfa")
        signIn.buttons["Cancel"].click()
        XCTAssertFalse(signIn.waitForExistence(timeout: 1))
        XCTAssertEqual(settings.popUpButtons["saveDestination"].value as? String, "This Mac")
        settings.toolbars.buttons["General"].click()
        XCTAssertFalse(settings.switches["recordDiagnosticActivity"].exists)
        settings.toolbars.buttons["About"].click()
        XCTAssertTrue(settings.switches["recordDiagnosticActivity"].exists)
        attach(settings.screenshot(), name: "About diagnostics")
    }

    func testCompactTitleAndFormattingMenu() {
        let restoreClipboard = clipboardRestoration()
        defer { restoreClipboard() }
        let app = launchPad(format: "md")
        defer { app.terminate() }
        let toggle = app.menuButtons["formattingMenu"].firstMatch
        expectReady(toggle)
        let frame = app.dialogs.firstMatch.frame
        XCTAssertEqual(frame.width, 740, accuracy: 1)
        XCTAssertEqual(frame.height, 480, accuracy: 1)
        app.typeText("Selected words")
        let title = app.staticTexts["documentTitle"].firstMatch
        title.doubleClick()
        let name = app.textFields["Name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(name.frame.width, frame.width * 0.6)
        // An unnamed draft offers the name Save would give it.
        XCTAssertFalse((name.value as? String ?? "").isEmpty, app.debugDescription)
        XCTAssertFalse(app.staticTexts[".md"].exists, "Rename edits only the name")
        app.typeText("Small")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Small.md"].firstMatch.waitForExistence(timeout: 5))
        app.typeKey("a", modifierFlags: .command)
        for level in 1...3 {
            for _ in 0..<2 {
                toggle.click()
                app.menuItems["Headings"].firstMatch.click()
                let command = app.menuItems["Heading \(level)"].firstMatch
                XCTAssertTrue(command.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertFalse(app.menuItems["Body"].exists)
                command.click()
            }
        }
        toggle.click()
        app.menuItems["Text style"].firstMatch.click()
        app.menuItems["Bold"].firstMatch.click()
        // Menu actions retain the selected text and restore editing focus.
        app.typeText("Replacement")
        app.typeKey("c", modifierFlags: [.command, .shift])
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            NSPasteboard.general.string(forType: .string) == "Replacement"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 5), .completed)
        attach(app.dialogs.firstMatch.screenshot(), name: "Bare toolbar selected formatting")
    }

    func testFormatSwitchVisibilityKeepsPlainTextAndNativeEditing() {
        let restoreClipboard = clipboardRestoration()
        defer { restoreClipboard() }
        let app = launchPad(format: "txt")
        defer { app.terminate() }
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        let source = "First short line\nSecond line\n\nWrapped text that stays editable."
        // Paste the multiline fixture; synthesized Return can insert twice on a remote desktop.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source, forType: .string)
        app.typeKey("v", modifierFlags: .command)
        app.typeKey(.upArrow, modifierFlags: .command)
        app.typeKey(.downArrow, modifierFlags: [.shift, .command])
        attach(app.dialogs.firstMatch.screenshot(), name: "TXT selected paragraphs hug text")
        app.typeKey("c", modifierFlags: .command)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), source)
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows["com_apple_SwiftUI_Settings_window"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.toolbars.buttons["Editor"].click()
        let option = settings.switches["showFormatToggle"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
        option.click()
        XCTAssertFalse(app.buttons["documentFormat"].exists)
        XCTAssertEqual(editor.value as? String, source)
        option.click()
        XCTAssertTrue(app.buttons["documentFormat"].exists)
        XCTAssertEqual(app.buttons["documentFormat"].value as? String, "TXT")
        editor.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Changed")
        expectValue("Changed", in: editor)
        app.typeKey("z", modifierFlags: .command)
        expectValue(source, in: editor)
        app.typeKey(.downArrow, modifierFlags: .command)
        app.typeText(" é")
        expectValue(source + " é", in: editor)
        attach(app.dialogs.firstMatch.screenshot(), name: "TXT native undo and accented editing")
    }

    func testEnabledFormatsPreserveDraftAndCycleFooter() {
        let app = launchPad(format: "txt", appearance: "light", enabledFormats: "(md, txt, rtf)")
        defer { app.terminate() }
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("Keep this draft é")
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows["com_apple_SwiftUI_Settings_window"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.toolbars.buttons["Files"].click()
        attach(settings.screenshot(), name: "Files settings initial default window")
        settings.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -600)
        XCTAssertTrue(settings.buttons["chooseSaveFolder"].isHittable, settings.debugDescription)
        XCTAssertTrue(settings.staticTexts["Name pattern"].isHittable, settings.debugDescription)
        settings.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: 600)
        settings.toolbars.buttons["Editor"].click()
        settings.popUpButtons["enabledFormats"].click()
        let markdown = app.menuItems["enableFormat-md"].firstMatch
        let plainText = app.menuItems["enableFormat-txt"].firstMatch
        let rtf = app.menuItems["enableFormat-rtf"].firstMatch
        XCTAssertTrue(markdown.waitForExistence(timeout: 5), app.debugDescription)
        attach(settings.screenshot(), name: "Files settings at default height on selection")
        attachFormatState([markdown, plainText, rtf], name: "Format choices before disabling formats")
        XCTAssertEqual(settings.popUpButtons["enabledFormats"].value as? String, "3 formats")
        markdown.click()
        settings.popUpButtons["enabledFormats"].click()
        attachFormatState([markdown, plainText, rtf], name: "Format choices after disabling Markdown")
        attach(settings.screenshot(), name: "Default Files settings after disabling Markdown")
        rtf.click()
        settings.popUpButtons["enabledFormats"].click()
        attachFormatState([markdown, plainText, rtf], name: "Format choices after disabling RTF")
        attach(settings.screenshot(), name: "Default Files settings with only Plain Text enabled")
        XCTAssertFalse(plainText.isEnabled, "The last enabled format stays selected")
        XCTAssertFalse(app.buttons["documentFormat"].exists)
        XCTAssertTrue(app.staticTexts["documentFormatLabel"].exists)
        XCTAssertEqual(editor.value as? String, "Keep this draft é")
        app.typeKey(.escape, modifierFlags: [])
        settings.toolbars.buttons["Editor"].click()
        let visibility = settings.switches["showFormatToggle"].firstMatch
        visibility.click()
        XCTAssertFalse(app.staticTexts["documentFormatLabel"].exists)
        visibility.click()
        settings.popUpButtons["enabledFormats"].click()
        markdown.click()
        settings.popUpButtons["enabledFormats"].click()
        plainText.click()
        settings.popUpButtons["enabledFormats"].click()
        XCTAssertEqual(editor.value as? String, "Keep this draft é")
        XCTAssertFalse(markdown.isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(settings.popUpButtons["defaultFormat"].value as? String == "Markdown (.md)")
        attach(settings.screenshot(), name: "Editor settings with one enabled format and retained TXT draft")
        let footer = app.buttons["documentFormat"].firstMatch
        XCTAssertTrue(footer.exists)
        XCTAssertEqual(footer.value as? String, "TXT")
        footer.click()
        let formatLabel = app.staticTexts["documentFormatLabel"]
        XCTAssertTrue(formatLabel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 5), "The draft now uses the Markdown editor")
        XCTAssertFalse(footer.exists, "The single enabled format becomes a static label after conversion")
        XCTAssertFalse(app.menuButtons["documentFormat"].exists, "The footer no longer exposes a format menu")
        app.typeKey(",", modifierFlags: .command)
        settings.toolbars.buttons["Editor"].click()
        settings.popUpButtons["enabledFormats"].click()
        plainText.click()
        settings.popUpButtons["enabledFormats"].click()
        rtf.click()
    }

    func testLongFilenameAndFormattingMenuAtEveryWidth() {
        for appearance in ["light", "dark"] {
            let app = launchPad(format: "md", appearance: appearance)
            let toggle = app.menuButtons["formattingMenu"].firstMatch
            expectReady(toggle)
            app.typeText("A selected paragraph")
            app.staticTexts["documentTitle"].firstMatch.doubleClick()
            app.typeText(String(repeating: "Long filename ", count: 8))
            app.typeKey(.return, modifierFlags: [])
            app.typeKey("a", modifierFlags: .command)
            let window = app.dialogs.firstMatch
            for width in [820.0, 700.0, 520.0] {
                let frame = window.frame
                app.activate()
                let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                    .withOffset(CGVector(dx: 1, dy: 0))
                let destination = window.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: width + 1, dy: frame.height / 2))
                edge.click(forDuration: 0.2, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.2)
                XCTAssertEqual(window.frame.width, width, accuracy: 4)
                let title = app.staticTexts["documentTitle"].firstMatch
                XCTAssertLessThan(title.frame.maxX, toggle.frame.minX)
                XCTAssertTrue(toggle.isHittable)
                XCTAssertTrue(app.buttons["Save"].firstMatch.isHittable)
                XCTAssertTrue(app.buttons["historyMenu"].firstMatch.isHittable)
                XCTAssertTrue(app.buttons["Share"].firstMatch.isHittable)
                XCTAssertLessThan(app.buttons["Share"].firstMatch.frame.maxX, app.buttons["historyMenu"].firstMatch.frame.minX)
                XCTAssertLessThan(app.buttons["historyMenu"].firstMatch.frame.maxX, app.buttons["Save"].firstMatch.frame.minX)
                XCTAssertFalse(app.menuButtons["formattingOverflow"].exists)
                toggle.click()
                XCTAssertTrue(app.menuItems["Quote"].firstMatch.waitForExistence(timeout: 5))
                app.typeKey(.escape, modifierFlags: [])
                attach(window.screenshot(), name: "\(appearance) long title and formatting at \(Int(width)) points")
                title.doubleClick()
                let field = app.textFields["Name"].firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 5))
                XCTAssertFalse(app.staticTexts[".md"].exists)
                XCTAssertLessThan(field.frame.maxX, toggle.frame.minX)
                app.typeKey(.escape, modifierFlags: [])
            }
            app.terminate()
        }
    }

    private func clipboardRestoration() -> @MainActor () -> Void {
        let board = NSPasteboard.general
        let saved = (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        return {
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
        }
    }

    private func launchPad(format: String, appearance: String = "dark", enabledFormats: String = "(md, txt, rtf)") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-pad.onboardingCompleted", "YES", "-pad.format", format,
                               "-pad.saveAutomatically", "NO", "-pad.floating", "NO",
                               "-quickPadWidth", "740", "-quickPadHeight", "480",
                               "-showInDock", "YES", "-menuBarItem", "NO", "-showFormatToggle", "YES", "-appearance", appearance]
        app.launchArguments += ["-pad.enabledFormats", enabledFormats]
        app.launchArguments += sharedUITestLaunchArguments
        app.launch()
        app.typeKey("n", modifierFlags: .command)
        return app
    }

    private func attachFormatState(_ items: [XCUIElement], name: String) {
        let text = items.map { "\($0.identifier): value=\(String(describing: $0.value)) enabled=\($0.isEnabled) hittable=\($0.isHittable) frame=\($0.frame)" }.joined(separator: "\n")
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .deleteOnSuccess
        add(attachment)
    }

    private func expectReady(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
    }

    private func expectValue(_ value: String, in element: XCUIElement) {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 5), .completed, element.debugDescription)
    }
}
