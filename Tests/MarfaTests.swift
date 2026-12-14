import AppKit
import Foundation
import Marfa
import MarfaTesting
import Synchronization
import Testing
@testable import Pad

@MainActor
@Suite struct MarfaDraftTests {
    @Test(arguments: [MarfaSetup.feed, .library])
    func firstTextCreatesAnItemInTheDestinationsTier(_ destination: MarfaSetup) async throws {
        let fixture = try await MarfaFixture(setup: destination)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let title = pad.drafts.nextNoteTitle(now: pad.currentDate())
        pad.text = "# Groceries\n\nmilk"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let item = try #require(try await fixture.item())
        #expect(item.type == "core.note")
        #expect(item.tier == destination.tier)
        #expect(item.body == "# Groceries\n\nmilk")
        #expect(item.title == title)
        #expect(fixture.creates.count == 1)
        #expect(!pad.isDirty)
    }

    @Test func offSendsNothing() async throws {
        let fixture = try await MarfaFixture(setup: .off)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "stays on this Mac"
        #expect(!fixture.pause.isWaiting)
        pad.close()
        #expect(await pad.flushToMarfa())
        #expect(pad.marfaLink == nil)
        #expect(fixture.fake.writes.isEmpty)
        #expect(pad.text == "stays on this Mac")
        #expect(pad.isDirty)
    }

    @Test func aDestinationIsIgnoredWhileSignedOut() async throws {
        let fixture = try await MarfaFixture(setup: .feed, signedIn: false)
        defer { fixture.cleanUp() }
        fixture.pad.text = "not signed in"
        #expect(!fixture.pad.keepsInMarfa)
        #expect(!fixture.pause.isWaiting)
        #expect(fixture.fake.writes.isEmpty)
    }

    @Test func aPauseInTypingSendsTheLatestTextOnce() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        for text in ["h", "he", "hello"] { pad.text = text }
        #expect(fixture.fake.writes.isEmpty)
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(fixture.creates.count == 1)
        #expect(try await fixture.item()?.body == "hello")
        #expect(fixture.fake.writes.filter { $0.kind == .updateItem }.isEmpty)
    }

    @Test func blankTextCreatesNothing() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.pad.text = "  \n"
        fixture.pause.fire()
        _ = await fixture.pad.marfaSending?.value
        #expect(fixture.pad.marfaLink == nil)
        #expect(fixture.fake.writes.isEmpty)
    }

    @Test func saveMovesAFeedPadToTheLibraryAndConfirms() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "draft"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        await pad.saveToMarfa()
        try await fixture.drain()
        let item = try #require(try await fixture.item())
        #expect(item.tier == .library)
        #expect(item.body == "draft")
        #expect(pad.notice == "Saved to Marfa")
        #expect(fixture.creates.count == 1)
        let move = try #require(fixture.fake.writes.last { $0.kind == .updateItem })
        #expect(move.verdict == .accepted)
        #expect(move.body["tier"]?.string == "library")
        #expect(move.body["properties"]?.object?.members.isEmpty == true)
    }

    @Test func saveInLibraryModeSendsAtOnce() async throws {
        let fixture = try await MarfaFixture(setup: .library)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "now"
        #expect(fixture.fake.writes.isEmpty)
        await pad.saveToMarfa()
        #expect(try await fixture.item()?.body == "now")
        #expect(try await fixture.item()?.tier == .library)
        #expect(pad.notice == "Saved to Marfa")
        #expect(!fixture.pause.isWaiting)
    }

    /// The Save menu item follows `canSave`, so ⌘S works on a pad whose text Marfa already holds.
    @Test(arguments: [MarfaSetup.feed, .library])
    func saveWorksOnAPadWithNothingUnsent(_ destination: MarfaSetup) async throws {
        let fixture = try await MarfaFixture(setup: destination)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("sent")
        #expect(!pad.isDirty)
        #expect(pad.canSave)
        pad.save()
        try await waitUntil("the pad to confirm") { pad.notice == "Saved to Marfa" }
        try await fixture.drain()
        #expect(try await fixture.item()?.tier == .library)
        #expect(fixture.creates.count == 1)
    }

    @Test func richTextStaysOnThisMac() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.replaceDraft(format: .rtf, text: "{\\rtf1 styled}")
        #expect(!pad.keepsInMarfa)
        #expect(!fixture.pause.isWaiting)
        #expect(pad.queueMarfaSend() == nil)
        pad.close()
        _ = await pad.marfaSending?.value
        #expect(fixture.fake.writes.isEmpty)
    }

    @Test func closingSendsWhatTypingLeft() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "closing"
        pad.close()
        _ = await pad.marfaSending?.value
        #expect(try await fixture.item()?.body == "closing")
        #expect(pad.text == "closing")
        #expect(!pad.isDirty)
    }

    @Test func quittingSendsWhatTypingLeftWithoutAsking() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.pad.text = "quitting"
        #expect(await fixture.workspace.prepareToTerminate())
        #expect(try await fixture.item()?.body == "quitting")
        #expect(fixture.alerts.alerts.isEmpty)
    }

    @Test func newDraftSendsThePadAndStartsAFreshOne() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "first"
        pad.newFile()
        try await waitUntil("the expired pad to clear") { pad.text.isEmpty && !pad.isBusy }
        #expect(pad.marfaLink == nil)
        #expect(fixture.fake.writes.first { $0.kind == .createItem } != nil)
        #expect(try await fixture.fake.copy.items.list(ListFilters(types: ["core.note"])).rows.map(\.body) == ["first"])
        #expect(fixture.alerts.alerts.isEmpty)
    }

    @Test(arguments: [false, true])
    func clearingAfterExpiryKeepsTheItemAndStartsAFreshPad(_ explained: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.drafts.explainedClearing = explained
        let start = Date(timeIntervalSince1970: 1_790_113_017)
        pad.text = "kept in Marfa"
        pad.close(now: start)
        _ = await pad.marfaSending?.value
        let id = try #require(pad.marfaLink?.itemID)
        pad.showCurrent(now: start.addingTimeInterval(901))
        #expect(pad.text.isEmpty)
        #expect(pad.marfaLink == nil)
        #expect(try await fixture.fake.copy.items.get(id)?.body == "kept in Marfa")
        let expected: [PadAlert] = explained ? [] : [.draftSentToMarfa(clearing: pad.drafts.clearingDescription)]
        #expect(fixture.alerts.alerts == expected)
        #expect(fixture.alerts.last?.message.contains("lost") != true)
    }

    @Test func aPadWhoseTextDidNotReachTheCopyIsNotCleared() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let start = Date(timeIntervalSince1970: 1_790_113_017)
        pad.text = "first"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        pad.marfaLink?.refused = true
        pad.text = "unsent"
        pad.close(now: start)
        _ = await pad.marfaSending?.value
        pad.showCurrent(now: start.addingTimeInterval(901))
        #expect(pad.text == "unsent")
    }

    @Test func aRefusedCreateIsNotClearedWhenItExpires() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.fake.verdict = { $0.kind == .createItem ? .refused(Refusal(reason: "refused", code: "invalid_properties")) : .accepted }
        pad.text = "refused"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        try await waitUntil("the refusal to stop sending") { pad.marfaLink?.refused == true }
        #expect(pad.marfaLink?.itemID == nil)
        expectKeptOverExpiry(pad, text: "refused")
    }

    @Test func aPadOfATypeTheCopyCannotTakeIsNotClearedWhenItExpires() async throws {
        let fixture = try await MarfaFixture(setup: .feed, type: "core.journal")
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "unknown type"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(pad.error == PadMarfaProblem.typeNotAllowed.message)
        expectKeptOverExpiry(pad, text: "unknown type")
    }

    @Test func aPadWhoseCopyCouldNotOpenIsNotClearedWhenItExpires() async throws {
        let fixture = try await MarfaFixture(setup: .feed, openFailures: [CocoaError(.fileReadCorruptFile)],
                                             hydrates: false)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        try await waitUntil("the copy to fail to open") { fixture.library.problem == .unavailable }
        pad.text = "no copy"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(pad.keepsInMarfa)
        #expect(pad.marfaLink?.itemID == nil)
        expectKeptOverExpiry(pad, text: "no copy")
    }

    /// Closes the pad and shows it after the clear time, with the clearing already explained.
    private func expectKeptOverExpiry(_ pad: PadDocument, text: String) {
        pad.drafts.explainedClearing = true
        let start = Date(timeIntervalSince1970: 1_790_113_017)
        pad.close(now: start)
        pad.showCurrent(now: start.addingTimeInterval(901))
        #expect(pad.text == text)
        #expect(pad.isDirty)
    }

    @Test func editsChainWithoutConflict() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        // Two edits queued behind the unsent create, then two more after each drain.
        for (text, drains) in [("one", false), ("two", false), ("three", true), ("four", true), ("five", false)] {
            pad.text = text
            fixture.pause.fire()
            _ = await pad.marfaSending?.value
            if drains { try await fixture.drain() }
        }
        try await fixture.drain()
        #expect(pad.error == nil)
        let item = try #require(try await fixture.item())
        #expect(item.body == "five")
        let updates = fixture.fake.writes.filter { $0.kind == .updateItem }
        #expect(updates.count == 4)
        #expect(fixture.fake.writes.allSatisfy { $0.verdict == .accepted })
        // The fake moves the edits queued behind the create and behind each edit onto the version its answer made.
        #expect(updates.map(\.baseVersion) == [1, 2, 3, 4])
    }

    @Test func theCopyForgetsWritesOnceThePadHandledTheirAnswers() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("one")
        pad.text = "two"
        fixture.pause.fire()
        await fixture.idle()
        let update = try #require(fixture.updates(on: id).last)
        try await fixture.drain()
        try await fixture.heard(update.id)
        try await waitUntil("the copy to forget every answered write") { try await fixture.queued().isEmpty }
    }

    /// PadPad never cuts a title it stores. Only what a window shows is shortened.
    @Test func aRenameTitlesTheItemWithTheWholeName() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        // The first line never titles the note.
        pad.text = "\n## Plan  \nsteps"
        #expect(pad.marfaTitle.isEmpty)
        pad.pendingName = "Trip"
        #expect(pad.marfaTitle == "Trip")
        let long = String(repeating: "x", count: 300)
        pad.pendingName = long
        #expect(pad.marfaTitle == long)
        fixture.pause.fire()
        await fixture.idle()
        let create = try #require(fixture.creates.last)
        #expect(create.body["properties"]?.object?["title"]?.string == long)
        #expect(pad.marfaLink?.title == long)
        #expect(pad.marfaTitle == long)
        #expect(pad.displayName.count == 120)
        #expect(pad.displayName.hasSuffix("…"))
    }
}

@MainActor
@Suite struct MarfaVersionTests {
    @Test func anotherDevicesChangeReloadsAPadWithNoUnsentText() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("mine")
        try await fixture.editElsewhere(id, body: "theirs")
        fixture.fake.send(Change(origin: .server(event: "item.updated", cursor: "1"), itemId: id, edgeId: nil))
        try await waitUntil("the pad to reload the other device's text") { pad.text == "theirs" }
        #expect(!pad.isDirty)
        #expect(pad.marfaLink?.typedOn == 2)
        pad.text = "theirs, then mine"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let update = try #require(fixture.fake.writes.last)
        #expect(update.kind == .updateItem)
        #expect(update.baseVersion == 2)
        try await fixture.drain()
        #expect(fixture.fake.writes.last?.verdict == .accepted)
    }

    @Test func anotherDevicesChangeMergesWithUnsentTextAsRead() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("mine")
        pad.text = "mine, edited"
        try await fixture.editElsewhere(id, body: "theirs")
        fixture.fake.send(Change(origin: .server(event: "item.updated", cursor: "1"), itemId: id, edgeId: nil))
        _ = await pad.reconcileWithMarfa()?.value
        #expect(pad.text == "mine, edited")
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(pad.error == nil)
        let update = try #require(fixture.fake.writes.last)
        #expect(update.kind == .updateItem)
        // Sent as read on the version the pad showed, behind the other device's version 2.
        #expect(update.baseVersion == 1)
        try await fixture.drain()
        #expect(fixture.fake.writes.last?.verdict == .accepted)
        #expect(try await fixture.item()?.body == "mine, edited")
    }

    @Test func aPadDeletedElsewhereStopsSendingAndSaveKeepsItAsANewItem() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("doomed")
        _ = try await fixture.fake.copy.items.delete(id)
        try await fixture.drain()
        let before = fixture.fake.writes.count
        pad.text = "doomed, still typing"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(pad.marfaLink?.deletedElsewhere == true)
        #expect(pad.error == PadDocument.deletedElsewhere)
        #expect(pad.isDirty)
        pad.text = "doomed, typing more"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(fixture.fake.writes.count == before)
        await pad.saveToMarfa()
        let newID = try #require(pad.marfaLink?.itemID)
        #expect(newID != id)
        let item = try #require(try await fixture.fake.copy.items.get(newID))
        #expect(item.body == "doomed, typing more")
        #expect(item.tier == .library)
        #expect(item.tags.isEmpty)
        #expect(pad.error == nil)
        #expect(!pad.isDirty)
    }

    @Test(arguments: [("invalid_properties", PadMarfaProblem.refused), ("contract_mismatch", .needsUpdate)])
    func aRefusedChangeKeepsTheTextAndStopsSendingUntilSave(_ code: String, _ problem: PadMarfaProblem) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("accepted")
        fixture.fake.verdict = { $0.kind == .updateItem ? .refused(Refusal(reason: "refused", code: code)) : .accepted }
        pad.text = "refused"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        try await waitUntil("the refusal to stop sending") { pad.marfaLink?.refused == true }
        #expect(pad.error == problem.message)
        #expect(pad.text == "refused")
        #expect(pad.isDirty)
        let before = fixture.fake.writes.count
        pad.text = "refused, still"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(fixture.fake.writes.count == before)
        fixture.fake.verdict = { _ in .accepted }
        await pad.saveToMarfa()
        try await fixture.drain()
        #expect(pad.marfaLink?.refused == false)
        #expect(try await fixture.item()?.body == "refused, still")
        #expect(pad.notice == "Saved to Marfa")
    }

    @Test func aRefusedCreateMakesTheNextSaveCreateAgain() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.fake.verdict = { $0.kind == .createItem ? .refused(Refusal(reason: "refused", code: "invalid_properties")) : .accepted }
        pad.text = "first"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        try await waitUntil("the refusal to stop sending") { pad.marfaLink?.refused == true }
        #expect(pad.marfaLink?.itemID == nil)
        fixture.fake.verdict = { _ in .accepted }
        await pad.saveToMarfa()
        try await fixture.drain()
        #expect(fixture.creates.count == 2)
        #expect(try await fixture.item()?.body == "first")
    }

    @Test func signingOutAfterAConflictDropsTheClaimThatTheTextIsInACopy() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? .conflicted(siblingId: "kept-copy", fields: ["body"]) : .accepted }
        pad.text = "mine, conflicting"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        try await waitUntil("the pad to follow the kept copy") { pad.marfaLink?.itemID == "kept-copy" }
        #expect(pad.error == PadDocument.keptBoth)
        pad.text = "mine, conflicting, and typed after"
        #expect(await fixture.library.signOut { _ in true } == .signedOut)
        #expect(pad.text == "mine, conflicting, and typed after")
        #expect(pad.error != PadDocument.keptBoth, "a signed-out pad's later text is in no copy")
    }

    @Test func aConflictMovesThePadToTheCopyMarfaKept() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? .conflicted(siblingId: "kept-copy", fields: ["body"]) : .accepted }
        pad.text = "mine, conflicting"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        try await waitUntil("the pad to follow the kept copy") { pad.marfaLink?.itemID == "kept-copy" }
        #expect(pad.error == PadDocument.keptBoth)
        #expect(pad.marfaLink?.awaitingCopy == true)
        #expect(pad.marfaLink?.deletedElsewhere == false)
        #expect(pad.text == "mine, conflicting")
        // Until the copy holds Marfa's copy, the pad neither sends to the original nor counts the copy as deleted.
        let before = fixture.fake.writes.count
        pad.text = "mine, conflicting, more"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(fixture.fake.writes.count == before)
        #expect(pad.marfaLink?.deletedElsewhere == false)
        #expect(id != "kept-copy")
    }

    @Test func aTypeTheCopyDoesNotHoldSaysSo() async throws {
        let fixture = try await MarfaFixture(setup: .feed, type: "core.journal")
        defer { fixture.cleanUp() }
        fixture.pad.text = "unknown type"
        fixture.pause.fire()
        _ = await fixture.pad.marfaSending?.value
        #expect(fixture.pad.error == PadMarfaProblem.typeNotAllowed.message)
        #expect(fixture.fake.writes.isEmpty)
    }

    /// A sign-in whose approval left out writing the type isn't used: the Sign In sheet says what Marfa didn't allow, and
    /// while Save to is Marfa on that server, the pads say it too while the server answers, until a sign-in that holds
    /// it all.
    @Test(arguments: [false, true])
    func aSignInWhoseApprovalLeftOutAScopeSaysSo(_ withCode: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let library = fixture.library
        let address = try #require(fixture.settings.serverURL)
        func signIn() async throws {
            if withCode {
                _ = try await library.startCodeSignIn(to: address)?.finish()
            } else {
                try await library.signInWithBrowser(to: address)
            }
            try await waitUntil("the copy to open") { library.copy != nil }
        }
        fixture.signIns.leftOut = ["core.note:write"]
        await #expect(throws: PadSignInOutcome.scopesLeftOut(["core.note:write"])) { try await signIn() }
        #expect(PadSignInOutcome.scopesLeftOut(["core.note:write"]).message
            == "Marfa didn’t allow PadPad to save your pads. Sign in again and allow it to keep your pads in Marfa.")
        try await waitUntil("the copy to open") { library.copy != nil }
        #expect(library.scopesLeftOut == ["core.note:write"])
        #expect(library.problem == .scopesLeftOut(["core.note:write"]))
        #expect(fixture.pad.error?.text == "Marfa didn’t allow PadPad to save your pads.")
        #expect(fixture.pad.error?.hint == "Sign in again and allow it to keep your pads in Marfa.")
        fixture.fake.send(Change(origin: .serverReachable, itemId: nil, edgeId: nil))
        await fixture.idle()
        #expect(library.problem == .scopesLeftOut(["core.note:write"]))
        fixture.signIns.leftOut = []
        try await signIn()
        #expect(library.scopesLeftOut.isEmpty)
        #expect(library.problem == nil)
        #expect(fixture.settings.saveTo == .marfa)
    }

    /// Before Save to is Marfa, a sign-in whose approval left out writing the type keeps This Mac, and only the Sign In
    /// sheet says so. Nothing uses that sign-in, so it is ended.
    @Test(arguments: [false, true])
    func aSignInLeftOutWhileOnThisMacKeepsThisMac(_ withCode: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .off, signedIn: false)
        defer { fixture.cleanUp() }
        let library = fixture.library
        let address = try #require(fixture.settings.serverURL)
        fixture.signIns.leftOut = ["offline_access", "core.note:write"]
        await #expect(throws: PadSignInOutcome.scopesLeftOut(["core.note:write"])) {
            if withCode {
                _ = try await #require(library.startCodeSignIn(to: address)).finish()
            } else {
                try await library.signInWithBrowser(to: address)
            }
        }
        #expect(fixture.settings.saveTo == .thisMac)
        #expect(library.problem == nil)
        #expect(fixture.pad.error == nil)
        #expect(fixture.signIns.signOuts == 1)
        #expect(try fixture.signIns.server(at: address) == nil)
        #expect(!library.isSignedIn)
    }

    /// A code sign-in, like the browser's, uses a sign-in already kept for the address that writes the type, and starts
    /// none.
    @Test func aCodeSignInUsesAKeptSignInThatWritesTheType() async throws {
        let fixture = try await MarfaFixture(setup: .off)
        defer { fixture.cleanUp() }
        let address = try #require(fixture.settings.serverURL)
        fixture.signIns.keptScopes = ["core.note:write", "profile.name:read"]
        #expect(try await fixture.library.startCodeSignIn(to: address) == nil)
        #expect(fixture.signIns.codeSignIns == 0)
        #expect(fixture.settings.saveTo == .marfa)
        await fixture.library.switching?.value
        #expect(await fixture.library.workingCopy() != nil)
    }

    /// A key from the environment is the sign-in for its server: signing in uses it as it is, by browser or code, and
    /// starts neither.
    @Test(arguments: [false, true])
    func aKeyFromTheEnvironmentSignsInWithoutStartingASignIn(_ withCode: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .off)
        defer { fixture.cleanUp() }
        let address = try #require(fixture.settings.serverURL)
        fixture.signIns.usesKey = true
        fixture.signIns.keptScopes = nil
        if withCode {
            #expect(try await fixture.library.startCodeSignIn(to: address) == nil)
        } else {
            try await fixture.library.signInWithBrowser(to: address)
        }
        #expect(fixture.signIns.codeSignIns == 0)
        #expect(fixture.signIns.browserSignIns == 0)
        #expect(fixture.settings.saveTo == .marfa)
        await fixture.library.switching?.value
        #expect(await fixture.library.workingCopy() != nil)
    }

    /// The package adds `offline_access` to every request, and PadPad never reads the owner's name to write. PadPad
    /// can keep notes without either, so it says nothing of them.
    @Test(arguments: [false, true])
    func aSignInLackingOnlyScopesPadPadDoesNotNeedSaysNothing(_ withCode: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let library = fixture.library
        let address = try #require(fixture.settings.serverURL)
        func signIn() async throws {
            if withCode {
                _ = try await library.startCodeSignIn(to: address)?.finish()
            } else {
                try await library.signInWithBrowser(to: address)
            }
            try await waitUntil("the copy to open") { library.copy != nil }
        }
        fixture.signIns.leftOut = ["offline_access", "profile.name:read"]
        try await signIn()
        #expect(library.scopesLeftOut.isEmpty)
        #expect(library.problem == nil)
        #expect(fixture.pad.error == nil)
        // The kept sign-in ends, so the next one asks again.
        fixture.signIns.keptScopes = nil
        fixture.signIns.leftOut = ["offline_access", "core.note:write"]
        await #expect(throws: PadSignInOutcome.scopesLeftOut(["core.note:write"])) { try await signIn() }
        try await waitUntil("the copy to open") { library.copy != nil }
        #expect(library.problem == .scopesLeftOut(["core.note:write"]))
        #expect(fixture.pad.error?.text == "Marfa didn’t allow PadPad to save your pads.")
    }

    /// The Sign In sheet and the pads say what Marfa didn't allow in plain words, never as a scope or a type's ID,
    /// whatever type Save as names.
    @Test func whatMarfaDidNotAllowIsSaidInPlainWords() {
        for scopes in [["core.note:write"], ["core.task:write"], ["acme.recipe:write", "core.*:write"]] {
            let message = PadMarfaProblem.scopesLeftOut(scopes).message
            #expect(message.text == "Marfa didn’t allow PadPad to save your pads.")
            #expect(message.hint == "Sign in again and allow it to keep your pads in Marfa.")
            let sheet = PadSignInOutcome.scopesLeftOut(scopes).message ?? ""
            #expect(sheet == "Marfa didn’t allow PadPad to save your pads. Sign in again and allow it to keep your pads in Marfa.")
            #expect(!sheet.contains(":") && !sheet.contains("core.") && !sheet.contains("acme."))
        }
    }

    @Test func allNotesSaysWhatItListsForTheTypeSaveAsNames() {
        #expect(PadAllNotesModel.subtitle(type: "core.note", label: "Note") == "Every note in your Marfa, newest first")
        #expect(PadAllNotesModel.subtitle(type: "core.task", label: "Task") == "Every “Task” item in your Marfa, newest first")
        #expect(PadAllNotesModel.subtitle(type: "acme.recipe", label: nil)
            == "Every item of this type in your Marfa, newest first")
    }

    @Test func aContractMismatchSaysPadPadNeedsAnUpdate() {
        #expect(PadMarfaProblem(MarfaError.contractMismatch(served: "1", expected: 0, status: 412, writeSent: false,
                                                            message: "", server: nil)) == .needsUpdate)
        #expect(PadMarfaProblem.needsUpdate.message.text == "PadPad needs an update to work with this Marfa.")
    }
}

@MainActor
@Suite struct MarfaMappingTests {
    @Test func aCreateWritesThePatternTitleTheBodyThenTheTagsAndProperties() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.settings.setTags(["inbox", " work ", "inbox"])
        try fixture.settings.setProperties(json: #"{"project": "alpha", "body": "replaced", "title": "replaced"}"#)
        let pad = fixture.pad
        let title = pad.drafts.nextNoteTitle(now: pad.currentDate())
        #expect(!title.isEmpty)
        pad.text = "# Heading\n\ntagged"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let item = try #require(try await fixture.item())
        #expect(item.tags == ["inbox", "work"])
        #expect(item.properties["project"]?.string == "alpha")
        #expect(item.body == "# Heading\n\ntagged")
        // The pattern titles the note; the first line is not used.
        #expect(item.title == title)
        // A later edit sends only the text, and the title stays the pattern's.
        pad.text = "tagged, edited"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let update = try #require(fixture.fake.writes.last { $0.kind == .updateItem })
        let sent = try #require(update.body["properties"]?.object)
        #expect(Set(sent.members.map(\.key)) == ["body"])
        #expect(pad.marfaTitle == title)
    }

    /// A value the copy refuses, such as a property of the wrong kind for the type, is the pad's change not being
    /// accepted, never Marfa being out of reach. The pad keeps its text.
    @Test func aWriteTheCopyRefusesSaysMarfaDidNotAcceptIt() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.reads.writeBefore = { _ in
            throw MarfaError.validation(code: "validation_failed", message: "language must be a string", details: nil,
                                        server: nil)
        }
        pad.text = "refused text"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(pad.error?.text == "Marfa didn’t accept this pad’s last change.")
        #expect(pad.error?.hint == "Your text is still here.")
        #expect(pad.text == "refused text")
        #expect(PadMarfaProblem(MarfaError.validation(code: "", message: "", details: nil, server: nil)) == .refused)
    }

    @Test func aNewNoteHasNoTagsByDefault() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        #expect(fixture.settings.tags.isEmpty)
        _ = try await fixture.createSent("untagged")
        #expect(try await fixture.item()?.tags == [])
    }

    @Test func eachNoteTakesTheNextNumberOfThePattern() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let first = pad.drafts.nextNoteTitle(now: pad.currentDate())
        _ = try await fixture.createSent("one")
        #expect(pad.marfaLink?.title == first)
        pad.resetDocument()
        let second = pad.drafts.nextNoteTitle(now: pad.currentDate())
        #expect(second != first)
        _ = try await fixture.createSent("two")
        #expect(pad.marfaLink?.title == second)
    }

    @Test func theDraftMappingMergesPropertiesUnderTheTitleAndBody() throws {
        let target = PadMarfaTarget(tier: .library, type: "core.journal", tags: ["a"],
                                    properties: ["mood": "calm", "text": "lost", "name": "lost"])
        let draft = PadDocument.marfaDraft(PadMarfaText(title: "2026-11-30-1", body: "# Hello"), at: target, tier: .feed,
                                           fields: (title: "name", body: "text"))
        #expect(draft.type == "core.journal")
        #expect(draft.tier == .feed)
        #expect(draft.tags == ["a"])
        #expect(draft.properties["mood"]?.string == "calm")
        #expect(draft.properties["text"]?.string == "# Hello")
        #expect(draft.properties["name"]?.string == "2026-11-30-1")
    }

    @Test func listingsGoByTypeAndNeverByTag() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let other = try await fixture.fake.copy.items.create(Draft(type: "core.note", properties: ["body": "made elsewhere"],
                                                                     tags: ["elsewhere"]))
        let otherID = try #require(other.itemId)
        let task = try await fixture.fake.copy.items.create(Draft(type: "core.task", properties: ["title": "a task"]))
        let taskID = try #require(task.itemId)
        let id = try await fixture.createSent("a pad")
        #expect(Set(try await fixture.library.notes().map(\.id)) == [id, otherID])
        #expect(try await fixture.library.searchNotes("elsewhere").map(\.id) == [otherID])
        #expect(Set(try await fixture.library.searchNotes("  ").map(\.id)) == [id, otherID])
        #expect(try await fixture.library.note(taskID) == nil)
        #expect(try await fixture.library.note(otherID)?.body == "made elsewhere")
    }

    /// History lists the newest notes, which the copy picks, rather than reading every note to show a few.
    @Test func recentNotesAreTheNewestTheCopyPicks() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        for index in 0..<(PadMarfaLibrary.recentNotesLimit + 3) {
            _ = try await fixture.fake.copy.items.create(Draft(type: "core.note", properties: ["body": .string("note \(index)")]))
        }
        let all = try await fixture.library.notes()
        let recent = try await fixture.library.notes(limit: PadMarfaLibrary.recentNotesLimit)
        #expect(all.count == PadMarfaLibrary.recentNotesLimit + 3)
        #expect(recent.count == PadMarfaLibrary.recentNotesLimit)
        let oldestShown = try #require(recent.compactMap(\.updatedDate).min())
        let left = all.filter { note in !recent.contains { $0.id == note.id } }
        #expect(left.count == 3)
        #expect(left.allSatisfy { ($0.updatedDate ?? .distantPast) <= oldestShown })
        fixture.library.refreshRecentNotes()
        try await waitUntil("History to list the recent notes") {
            fixture.library.recentNotes.count == PadMarfaLibrary.recentNotesLimit
        }
    }

    @Test func saveAsListsOnlyTypesWithABodyFieldByLabel() {
        let types = [
            ItemType(id: "core.task", label: "Task", fields: [], titleField: "title", bodyField: nil),
            ItemType(id: "core.note", label: "Note", fields: [], titleField: "title", bodyField: "body"),
            ItemType(id: "acme.journal", label: "Journal", fields: [], titleField: "title", bodyField: "text"),
        ]
        #expect(PadMarfaLibrary.noteTypes(in: types).map(\.id) == ["acme.journal", "core.note"])
    }

    /// Save as lists the types the copy knows once it opens and again after each hydration, without Settings asking,
    /// so a Files tab already showing when the sign-in finishes isn't left with the chosen type alone. Signing out
    /// empties it.
    @Test func saveAsFollowsTheCopyWithoutBeingAsked() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let library = fixture.library
        try await waitUntil("Save as to list the copy's types") { library.noteTypeChoices.map(\.id).contains("core.note") }
        #expect(library.noteTypeChoices.allSatisfy { $0.bodyField != nil })
        #expect(await library.signOut { _ in true } == .signedOut)
        #expect(library.noteTypeChoices.isEmpty)
    }

    @Test func tagsAreTrimmedAndKeptOnce() throws {
        let defaults = try #require(UserDefaults.tracked(suiteName: "pad-marfa-tags-\(UUID().uuidString)"))
        let settings = PadMarfaSettings(defaults: defaults)
        #expect(settings.tags.isEmpty)
        settings.setTags(PadMarfaSettings.tags(from: " inbox, ,work,inbox "))
        #expect(PadMarfaSettings(defaults: defaults).tags == ["inbox", "work"])
    }

    @Test func aTypeRefusingAnUndeclaredPropertyShowsTheServersErrorAndKeepsTheNote() async throws {
        let fixture = try await MarfaFixture(setup: .library)
        defer { fixture.cleanUp() }
        try fixture.settings.setProperties(json: #"{"mood": "calm"}"#)
        fixture.fake.verdict = { write in
            write.kind == .createItem
                ? .refused(Refusal(reason: "invalid", code: "unknown_field", message: "The item has fields its type doesn't declare.",
                                   fields: [FieldRefusal(field: "mood", message: "not declared by core.note")]))
                : .accepted
        }
        let pad = fixture.pad
        pad.text = "keep me"
        await pad.saveToMarfa()
        try await fixture.drain()
        try await waitUntil("the refusal to show") { pad.error != nil }
        let hint = try #require(pad.error?.hint)
        #expect(hint.contains("The item has fields its type doesn't declare."))
        #expect(hint.contains("mood: not declared by core.note"))
        #expect(pad.text == "keep me")
    }

    /// Marfa refused a new note for a property its type doesn't declare. Once the person removes the property in
    /// Settings, Save creates the note from the settings as they are now, with the title the pad had.
    @Test func saveAfterRemovingARefusedPropertySendsTheNoteWithoutIt() async throws {
        let fixture = try await MarfaFixture(setup: .library)
        defer { fixture.cleanUp() }
        try fixture.settings.setProperties(json: #"{"mood": "calm"}"#)
        fixture.fake.verdict = { write in
            let hasMood = write.body["properties"]?.object?["mood"] != nil
            return write.kind == .createItem && hasMood
                ? .refused(Refusal(reason: "invalid", code: "unknown_field", message: "undeclared",
                                   fields: [FieldRefusal(field: "mood", message: "not declared")]))
                : .accepted
        }
        let pad = fixture.pad
        pad.text = "keep me"
        await pad.saveToMarfa()
        try await fixture.drain()
        try await waitUntil("the refusal to show") { pad.error != nil }
        let title = try #require(fixture.fake.writes.first { $0.kind == .createItem }?.body["properties"]?.object?["title"]?.string)
        fixture.settings.setProperties([:])
        await pad.saveToMarfa()
        try await fixture.drain()
        await fixture.library.recoveriesFinished()
        let creates = fixture.fake.writes.filter { $0.kind == .createItem }
        let accepted = try #require(creates.first { $0.verdict == .accepted },
                                    "no create accepted; moods sent: \(creates.map { $0.body["properties"]?.object?["mood"]?.string ?? "-" })")
        #expect(accepted.body["properties"]?.object?["mood"] == nil)
        #expect(accepted.body["properties"]?.object?["title"]?.string == title)
        #expect(accepted.body["properties"]?.object?["body"]?.string == "keep me")
        #expect(pad.notice == "Saved to Marfa")
        #expect(pad.error == nil)
        #expect(pad.marfaHoldsText())
    }
}

@MainActor
@Suite struct MarfaSaveToTests {
    @Test func keepUntilClearedLeavesTheDraftOnThisMacUntilSave() async throws {
        let fixture = try await MarfaFixture(setup: .untilCleared)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let title = pad.drafts.nextNoteTitle(now: pad.currentDate())
        pad.text = "local for now"
        #expect(!fixture.pause.isWaiting)
        #expect(!pad.keepsInMarfa)
        #expect(pad.savesToMarfa)
        #expect(fixture.fake.writes.isEmpty)
        await pad.saveToMarfa()
        let item = try #require(try await fixture.item())
        #expect(item.tier == .library)
        #expect(item.title == title)
        #expect(item.body == "local for now")
        #expect(pad.notice == "Saved to Marfa")
        #expect(pad.keepsInMarfa)
    }

    @Test(arguments: [PadMarfaPlace.feed, .library])
    func saveGoesToTheSavedPlace(_ place: PadMarfaPlace) async throws {
        let fixture = try await MarfaFixture(setup: .untilCleared)
        defer { fixture.cleanUp() }
        fixture.settings.saved = place
        fixture.pad.text = "saved"
        await fixture.pad.saveToMarfa()
        #expect(try await fixture.item()?.tier == place.tier)
    }

    @Test func savingMovesALibraryDraftToTheFeed() async throws {
        let fixture = try await MarfaFixture(setup: .library)
        defer { fixture.cleanUp() }
        fixture.settings.saved = .feed
        _ = try await fixture.createSent("typed into the library")
        #expect(try await fixture.item()?.tier == .library)
        await fixture.pad.saveToMarfa()
        try await fixture.drain()
        #expect(try await fixture.item()?.tier == .feed)
        #expect(fixture.creates.count == 1)
    }

    @Test func choosingFeedForDraftsSendsTheOpenDraft() async throws {
        let fixture = try await MarfaFixture(setup: .untilCleared)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "now kept in Marfa"
        #expect(!fixture.pause.isWaiting)
        fixture.settings.drafts = .feed
        #expect(pad.keepsInMarfa)
        #expect(fixture.pause.isWaiting)
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(try await fixture.item()?.tier == .feed)
        #expect(try await fixture.item()?.body == "now kept in Marfa")
    }

    @Test func choosingMarfaWithoutASignInOpensSignInAndCancelKeepsThisMac() async throws {
        let fixture = try await MarfaFixture(setup: .off, signedIn: false)
        defer { fixture.cleanUp() }
        #expect(!fixture.library.chooseMarfa())
        #expect(fixture.settings.saveTo == .thisMac)
    }

    @Test func choosingMarfaWithAUsableSignInChoosesItAtOnce() async throws {
        let fixture = try await MarfaFixture(setup: .off)
        defer { fixture.cleanUp() }
        fixture.signIns.keptScopes = ["core.note:write"]
        #expect(fixture.library.chooseMarfa())
        #expect(fixture.settings.saveTo == .marfa)
        await fixture.library.switching?.value
        #expect(await fixture.library.workingCopy() != nil)
    }

    @Test func signingInChoosesMarfaAndKeepsTheAddress() async throws {
        let fixture = try await MarfaFixture(setup: .off, signedIn: false)
        defer { fixture.cleanUp() }
        fixture.settings.server = ""
        let address = try #require(PadMarfaSettings.address(from: "marfa.example.org"))
        #expect(address.absoluteString == "https://marfa.example.org")
        try await fixture.library.signInWithBrowser(to: address)
        #expect(fixture.signIns.browserSignIns == 1)
        #expect(fixture.settings.server == "https://marfa.example.org")
        #expect(fixture.settings.saveTo == .marfa)
        #expect(fixture.library.isSignedIn)
        // Choosing Marfa again uses the sign-in it keeps.
        fixture.settings.saveTo = .thisMac
        await fixture.library.switching?.value
        try await fixture.library.signInWithBrowser(to: address)
        #expect(fixture.signIns.browserSignIns == 1)
        #expect(fixture.settings.saveTo == .marfa)
    }

    /// A typed scheme says the person means that host, so a name on their own network signs in as typed. Without a
    /// scheme, a bare word is more likely a typo than a server.
    @Test func anAddressWithASchemeMayNameAHostWithoutADot() throws {
        let local = try #require(PadMarfaSettings.address(from: "http://marfa-host:8080"))
        #expect(local.host() == "marfa-host")
        #expect(local.port == 8080)
        #expect(PadMarfaSettings.address(from: "https://marfa-host") != nil)
        #expect(PadMarfaSettings.address(from: "marfa-host") == nil)
        #expect(PadMarfaSettings.address(from: "marfa-host:8080") == nil)
        #expect(PadMarfaSettings.address(from: "localhost:8080")?.absoluteString == "https://localhost:8080")
        #expect(PadMarfaSettings.address(from: "http://user:secret@marfa-host") == nil)
    }

    @Test func aSignInThatCantWriteTheTypeIsNotUsed() async throws {
        let fixture = try await MarfaFixture(setup: .off, signedIn: false)
        defer { fixture.cleanUp() }
        fixture.signIns.keptScopes = ["core.task:write", "profile.name:read"]
        let address = try #require(fixture.settings.serverURL)
        let started = try #require(await fixture.library.startCodeSignIn(to: address))
        await #expect(throws: PadSignInOutcome.typeNotGranted) { try await started.finish() }
        #expect(fixture.settings.saveTo == .thisMac)
        #expect(fixture.signIns.signOuts == 1)
        #expect(!fixture.library.isSignedIn)
        #expect(PadSignInOutcome.typeNotGranted.message?.hasPrefix("Marfa allowed PadPad less") == true)
        #expect(PadSignInOutcome.canceled.message == nil)
    }

    /// On the server PadPad keeps notes on, a sign-in that can't write the type replaced the one the copy used, so the
    /// copy goes on with it and the pads say what Marfa didn't allow. It isn't ended, since the copy uses it.
    @Test func aSignInThatCantWriteTheTypeOnTheServerInUseSaysSo() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let library = fixture.library
        fixture.signIns.keptScopes = ["core.task:write", "profile.name:read"]
        let address = try #require(fixture.settings.serverURL)
        let started = try #require(await library.startCodeSignIn(to: address))
        await #expect(throws: PadSignInOutcome.typeNotGranted) { try await started.finish() }
        try await waitUntil("the copy to open") { library.copy != nil }
        #expect(fixture.signIns.signOuts == 0)
        #expect(library.problem == .scopesLeftOut(["core.note:write"]))
        #expect(fixture.settings.saveTo == .marfa)
    }

    /// Choosing another type in Save as and signing in again replaces the kept sign-in. The new one still writes the type
    /// the quick pad's item and open notes are kept in, so their edits aren't refused.
    @Test func signingInForAnotherTypeKeepsWritingTheTypeItReplaces() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let address = try #require(fixture.settings.serverURL)
        fixture.signIns.keptScopes = ["core.note:write", "profile.name:read"]
        let id = try await fixture.createSent("kept in a note")
        try #require(fixture.pad.marfaLink?.itemID == id)
        await fixture.library.chooseType("core.task")
        try #require(fixture.library.grantLacksType)
        try await fixture.library.signInWithBrowser(to: address)
        let scopes = try #require(fixture.signIns.keptScopes)
        #expect(!SystemPadSignIns.lacks("core.task", in: scopes))
        #expect(!SystemPadSignIns.lacks("core.note", in: scopes), "the sign-in no longer writes core.note: \(scopes)")
        #expect(!fixture.library.grantLacksType)
    }

    /// The code sign-in asks for the same scopes the browser's does, so it keeps writing the type it replaces too.
    @Test func signingInWithACodeForAnotherTypeKeepsWritingTheTypeItReplaces() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let address = try #require(fixture.settings.serverURL)
        fixture.signIns.keptScopes = ["core.note:write", "profile.name:read"]
        await fixture.library.chooseType("core.task")
        try #require(fixture.library.grantLacksType)
        _ = try #require(await fixture.library.startCodeSignIn(to: address))
        let asked = try #require(fixture.signIns.codeScopes.last)
        #expect(!SystemPadSignIns.lacks("core.task", in: asked), "the code sign-in didn't ask for core.task: \(asked)")
        #expect(!SystemPadSignIns.lacks("core.note", in: asked), "the code sign-in didn't ask for core.note: \(asked)")
        #expect(asked.contains("profile.name:read"))
    }

    /// Save to is This Mac and the store still holds writes Marfa hasn't taken, as after turning Marfa off offline.
    /// Signing in for another type that the approval then leaves out must not end the sign-in those writes need, and
    /// the next sign-in still asks for the type they are of.
    @Test func aSignInThatCantWriteTheTypeKeepsTheSignInWhileTheStoreHoldsWrites() async throws {
        let fixture = try await MarfaFixture(setup: .off, unsent: (pads: 1, writes: 2))
        defer { fixture.cleanUp() }
        let library = fixture.library
        let address = try #require(fixture.settings.serverURL)
        fixture.signIns.keptScopes = ["core.note:write", "profile.name:read"]
        await library.keptWritesDrained()
        await library.chooseType("core.task")
        fixture.signIns.leftOut = ["core.task:write"]
        await #expect(throws: PadSignInOutcome.scopesLeftOut(["core.task:write"])) {
            try await library.signInWithBrowser(to: address)
        }
        #expect(fixture.signIns.signOuts == 0, "ended the sign-in while the store holds unsent writes")
        #expect(library.isSignedIn, "signed out with unsent writes in the store")
        #expect(fixture.settings.saveTo == .thisMac)
        fixture.signIns.leftOut = []
        try await library.signInWithBrowser(to: address)
        let scopes = try #require(fixture.signIns.keptScopes)
        #expect(!SystemPadSignIns.lacks("core.task", in: scopes))
        #expect(!SystemPadSignIns.lacks("core.note", in: scopes), "the next sign-in lost core.note: \(scopes)")
    }

    @Test func theSignInAsksToReadTheOwnersName() {
        #expect(SystemPadSignIns.scopes(for: "core.note") == ["core.note:write", "profile.name:read"])
        #expect(SystemPadSignIns.scopes(for: "core.task", keeping: ["core.note:write", "profile.name:read", "core.task:write"])
            == ["core.task:write", "core.note:write", "profile.name:read"])
        #expect(!SystemPadSignIns.types(in: ["core.note:write", "profile.name:read"]).contains("profile.name"))
    }

    @Test func theAccountRowShowsTheOwnersName() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.signIns.ownerName = "Ada Lovelace"
        fixture.library.refreshAccountName()
        try await waitUntil("the name to arrive") { fixture.library.accountName == "Ada Lovelace" }
        #expect(fixture.settings.displayAddress == "marfa.example.com")
        _ = await fixture.library.signOut { _ in true }
        #expect(fixture.library.accountName == nil)
    }

    @Test func signingOutSaysSoOnlyWhenTheServerCouldNotConfirmTheEnd() async throws {
        let confirmed = try await MarfaFixture(setup: .feed)
        defer { confirmed.cleanUp() }
        #expect(await confirmed.library.signOut { _ in true } == .signedOut)
        #expect(confirmed.library.signOutNotice == nil)

        let unconfirmed = try await MarfaFixture(setup: .feed)
        defer { unconfirmed.cleanUp() }
        unconfirmed.signIns.signOutOutcome = .notConfirmed
        #expect(await unconfirmed.library.signOut { _ in true } == .signedOut)
        #expect(unconfirmed.library.signOutNotice == PadMarfaLibrary.unconfirmedSignOutNotice)
        #expect(!unconfirmed.library.isSignedIn)

        try await unconfirmed.library.signInWithBrowser(to: try #require(unconfirmed.settings.serverURL))
        #expect(unconfirmed.library.signOutNotice == nil)
    }

    @Test func signingOutReturnsSaveToToThisMac() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        #expect(await fixture.library.signOut { _ in true } == .signedOut)
        #expect(fixture.settings.saveTo == .thisMac)
        #expect(PadMarfaSettings(defaults: fixture.defaults).saveTo == .thisMac)
        #expect(await fixture.library.workingCopy() == nil)
    }

    @Test func signingOutFromSettingsCountsUnsentWritesAndCancelKeepsMarfa() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        try await fixture.queueUnsent(pads: 1)
        fixture.alerts.confirms = false
        await fixture.workspace.signOutOfMarfa()
        #expect(fixture.alerts.alerts == [.signOutUnsent(pads: 1)])
        #expect(fixture.settings.saveTo == .marfa)
        #expect(fixture.signIns.signOuts == 0)
        fixture.alerts.confirms = true
        await fixture.workspace.signOutOfMarfa()
        #expect(fixture.settings.saveTo == .thisMac)
        #expect(fixture.signIns.signOuts == 1)
        #expect(fixture.workspace.marfaError == nil)
    }
}

@MainActor
@Suite struct MarfaAllNotesTests {
    @Test func aNoteOpensInItsOwnWindowAndSavesBackToItsItem() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let made = try await fixture.fake.copy.items.create(Draft(type: "core.note",
                                                                    properties: ["title": "Elsewhere", "body": "from another app"],
                                                                    tier: .library))
        try await fixture.drain()
        let id = try #require(made.itemId)
        let item = try #require(try await fixture.library.note(id))
        await fixture.workspace.openNote(item.id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        #expect(window.text == "from another app")
        #expect(window.displayName == "Elsewhere")
        #expect(window.keepsInMarfa)
        #expect(!window.isDirty)
        // Opening it again brings the same window forward.
        await fixture.workspace.openNote(item.id)
        #expect(fixture.workspace.documents.filter { $0.marfaNoteID == id }.count == 1)

        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "edited in PadPad"
        pause.fire()
        _ = await window.marfaSending?.value
        try await fixture.drain()
        let saved = try #require(try await fixture.fake.copy.items.get(id))
        #expect(saved.body == "edited in PadPad")
        #expect(saved.title == "Elsewhere")
        #expect(saved.tier == .library)
        #expect(fixture.creates.count == 1, "only the note made elsewhere was created")
        #expect(window.marfaHoldsText())

        window.text = "saved with Save"
        await window.saveToMarfa()
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(id)?.body == "saved with Save")
        #expect(try await fixture.fake.copy.items.get(id)?.tier == .library)
        #expect(window.notice == "Saved to Marfa")
    }

    @Test func historyListsNotesWhileSaveToIsMarfa() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await fixture.createSent("in history")
        fixture.library.refreshRecentNotes()
        try await waitUntil("History to list the note") {
            fixture.workspace.historyItems(for: fixture.pad).contains { $0.id == "marfa:" + id }
        }
        fixture.settings.setup = .off
        await fixture.library.switching?.value
        #expect(!fixture.workspace.historyItems(for: fixture.pad).contains { $0.id.hasPrefix("marfa:") })
    }

    /// A list can show a note as it was. The window shows it as the copy holds it when it opens, so the text it counts
    /// as safe is the note's text now, and its first edit goes on that version.
    @Test func aNoteOpensAsTheCopyHoldsItNotAsTheListShowedIt() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let made = try await fixture.fake.copy.items.create(Draft(type: "core.note",
                                                                    properties: ["title": "Elsewhere", "body": "listed"],
                                                                    tier: .library))
        try await fixture.drain()
        let id = try #require(made.itemId)
        let listed = try #require(try await fixture.library.note(id))
        try await fixture.editElsewhere(id, body: "changed since")
        await fixture.workspace.openNote(listed.id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        #expect(window.text == "changed since")
        #expect(window.marfaLink?.typedOn == 2)
        #expect(window.marfaHoldsText())
        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "changed since\nand here"
        pause.fire()
        _ = await window.marfaSending?.value
        let update = try #require(fixture.updates(on: id).last)
        #expect(update.baseVersion == 2)
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(id)?.body == "changed since\nand here")
    }

    /// A note with no title is named by its first line in History and All Notes, shortened as a title is: whole up to
    /// 120 characters, otherwise cut with an ellipsis, so a cut line never reads as the whole name.
    @Test func anUntitledNoteIsNamedByItsFirstLineShortenedAsATitleIs() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let line = String(repeating: "A long first line ", count: 8).trimmingCharacters(in: .whitespaces)
        try #require(line.count > 120)
        let short = "Short first line, longer than eighty characters but not as long as one hundred and twenty."
        try #require(short.count > 80 && short.count <= 120)
        var names: [String] = []
        for body in [line + "\nmore", "\n  " + short + "\nmore"] {
            let made = try await fixture.fake.copy.items.create(Draft(type: "core.note", properties: ["body": .string(body)],
                                                                        tier: .library))
            try await fixture.drain()
            let id = try #require(made.itemId)
            let listed = try #require(try await fixture.library.note(id))
            #expect(listed.title == nil)
            names.append(PadWorkspace.noteName(listed))
        }
        #expect(names[0].count == 120)
        #expect(names[0].hasSuffix("…"))
        #expect(names[1] == short)
    }

    /// PadPad never cuts or rewrites a title it didn't make. Only what is shown is shortened.
    @Test func aLongTitleFromMarfaStaysWholeAndEditingTheBodyLeavesIt() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let title = String(repeating: "A long title ", count: 16).trimmingCharacters(in: .whitespaces)
        try #require(title.count > 120)
        let made = try await fixture.fake.copy.items.create(Draft(type: "core.note",
                                                                    properties: ["title": .string(title), "body": "start"],
                                                                    tier: .library))
        try await fixture.drain()
        let id = try #require(made.itemId)
        let listed = try #require(try await fixture.library.note(id))
        #expect(PadWorkspace.noteName(listed).count == 120)
        #expect(PadWorkspace.noteName(listed).hasSuffix("…"))
        await fixture.workspace.openNote(listed.id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        #expect(window.marfaLink?.title == title)
        #expect(window.marfaTitle == title)
        #expect(window.editableName == title)
        #expect(window.displayName.count == 120)
        #expect(window.displayName.hasSuffix("…"))
        #expect(window.marfaHoldsText())

        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "start\nA"
        pause.fire()
        _ = await window.marfaSending?.value
        let first = try #require(fixture.updates(on: id).last)
        try await fixture.drain()
        try await fixture.heard(first.id)
        window.text = "start\nA\nB"
        pause.fire()
        _ = await window.marfaSending?.value
        let updates = fixture.updates(on: id)
        #expect(updates.count == 2)
        // Nobody else changed the note, so the second edit goes on the version the first made, not as read.
        #expect(updates.last?.baseVersion == 2)
        for update in updates {
            let sent = PadMarfaFields(update, fields: (title: "title", body: "body")).title
            #expect(sent == nil || sent == title, "an edit sent the title as \(sent ?? "")")
        }
        try await fixture.drain()
        let saved = try #require(try await fixture.fake.copy.items.get(id))
        #expect(saved.title == title)
        #expect(saved.body == "start\nA\nB")
        #expect(window.marfaHoldsText())
    }

    /// The copy's row shows text PadPad queued that Marfa hasn't taken yet. A window that opens on it takes those
    /// writes as its own and sends nothing: it holds them, says so when Marfa refuses one, and Save sends the text.
    @Test func aNoteWithTextMarfaHasntTakenOpensHoldingThoseWrites() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nfirst")
        pad.text = "Trip\nfirst\nmore"
        fixture.pause.fire()
        await fixture.idle()
        let earlier = try #require(fixture.updates(on: id).last)
        pad.newFile(now: Date())
        try await waitUntil("the new draft to start") { !pad.isBusy }
        #expect(pad.marfaLink?.itemID != id)

        let before = fixture.fake.writes.count
        await fixture.workspace.openNote(id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        _ = await window.marfaSending?.value
        #expect(window.text == "Trip\nfirst\nmore")
        #expect(fixture.fake.writes.count == before, "opening the note sent its text again")
        #expect(window.marfaLink?.writes == [earlier.id])
        #expect(!window.isDirty)
        #expect(window.marfaHoldsText())

        fixture.fake.verdict = { write in
            write.id == earlier.id ? .refused(Refusal(reason: "refused", code: "invalid_properties")) : .accepted
        }
        try await fixture.drain()
        try await fixture.heard(earlier.id)
        await fixture.library.recoveriesFinished()
        #expect(fixture.recovered.isEmpty, "the window shows the text, so it needs no draft of its own")
        #expect(window.marfaLink?.refused == true)
        #expect(window.error != nil)
        #expect(!window.marfaHoldsText())
        #expect(try await fixture.fake.copy.items.get(id)?.body == "Trip\nfirst")

        await window.saveToMarfa()
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(id)?.body == "Trip\nfirst\nmore")
        #expect(window.marfaHoldsText())
    }

    /// Opening a note is read-only. The copy's row can still show text the person discarded, as with a write Marfa
    /// answered with a spent key, which no call takes out of the queue. Opening the note never sends it.
    @Test func openingANoteNeverSendsTextThePersonDiscarded() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        fixture.fake.verdict = { $0.kind == .updateItem ? .blocked(reason: .keySpent) : .accepted }
        pad.text = "kept\nsecret"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.send()
        try await waitUntil("the pad to stop sending") { pad.marfaLink?.refused == true }
        await fixture.library.recoveriesFinished()
        pad.resolveUnsavedChanges = { .discard }
        pad.newFile()
        try await waitUntil("the new draft to start") { !pad.isBusy }
        try #require(pad.marfaLink == nil)
        fixture.fake.verdict = { _ in .accepted }

        let before = fixture.fake.writes.count
        await fixture.workspace.openNote(id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        _ = await window.marfaSending?.value
        #expect(fixture.fake.writes.count == before, "opening the note queued a write")
        #expect(!window.isDirty)
        #expect(await window.flushToMarfa())
        #expect(fixture.fake.writes.count == before, "a flush after opening queued a write")
        try await fixture.drain()
        for write in fixture.fake.writes where write.verdict == .accepted {
            let body = write.body["properties"]?.object?["body"]?.string ?? ""
            #expect(!body.contains("secret"), "Marfa took discarded text in \(write.id)")
        }
    }

    /// Save to turns to This Mac while the pad's edit is unanswered. The pad keeps its text on this Mac, which settles
    /// the edit, and the edit may still reach Marfa. A window that opens on the note once Save to is Marfa again shows
    /// the edit's text but counts no pad's settled edit as safe, so it sends the text itself.
    @Test func aNoteWindowSendsTextOnlyASettledEditCarries() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nfirst")
        pad.newFile(now: Date())
        try await waitUntil("the new draft to start") { !pad.isBusy }
        await fixture.workspace.openNote(id)
        let first = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        fixture.fake.verdict = { _ in nil }
        first.text = "Trip\nfirst\nmore"
        fixture.settings.setup = .off
        try await waitUntil("the copy to close") { fixture.library.copy == nil }
        await fixture.library.switching?.value
        await fixture.library.keptWritesDrained()
        let edit = try #require(fixture.updates(on: id).last)
        try #require(edit.verdict == nil)
        // The person saves the window's text to a file.
        try #require(first.isDirty)
        first.save()
        try #require(fixture.settings.settledWrites.contains(edit.id))
        fixture.settings.setup = .feed
        try await waitUntil("the copy to hydrate") { fixture.library.copy != nil && fixture.library.hasHydrated }

        let before = fixture.fake.writes.count
        await fixture.workspace.openNote(id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id && $0 !== first })
        _ = await window.marfaSending?.value
        #expect(window.text == "Trip\nfirst\nmore")
        #expect(fixture.fake.writes.count == before, "opening the note queued a write")
        #expect(!window.marfaHoldsText(), "the window counted a settled edit's text as safe")
        #expect(window.isDirty, "the window showed unsafe text as saved")
        #expect(await window.flushToMarfa())
        #expect(window.marfaHoldsText())
        // The settled edit is refused, so only the window's edit carries the text. Were it taken, the real copy would
        // drop the property from the window's edit as unchanged, which the fake can't model.
        let refusal = Verdict.refused(Refusal(reason: "refused", code: "forbidden"))
        fixture.fake.verdict = { $0.id == edit.id ? refusal : .accepted }
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(id)?.body == "Trip\nfirst\nmore")
    }

    /// A window that opens on a note offline sends nothing, so a rename another device makes before PadPad is back
    /// online stands.
    @Test func openingANoteOfflineLeavesARenameMadeElsewhere() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        #expect(pad.rename(to: "Plan"))
        let id = try await fixture.createSent("first")
        try #require(try await fixture.fake.copy.items.get(id)?.title == "Plan")
        let server = TitleOnServer("Plan")
        fixture.fake.verdict = { _ in nil }
        pad.text = "first\nmore"
        fixture.pause.fire()
        await fixture.idle()
        let waiting = try #require(fixture.updates(on: id).last)
        try #require(waiting.body["properties"]?.object?["title"] == nil)
        pad.newFile(now: Date())
        try await waitUntil("the new draft to start") { !pad.isBusy }

        let before = fixture.fake.writes.count
        await fixture.workspace.openNote(id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        _ = await window.marfaSending?.value
        #expect(fixture.fake.writes.count == before, "opening the note queued a write")
        // Another device renames the note while this Mac is offline. Each write the server takes sets the title it
        // carries, the last one winning.
        server.title = "Trip"
        fixture.fake.verdict = { write in
            if let title = write.body["properties"]?.object?["title"]?.string { server.title = title }
            return .accepted
        }
        try await fixture.drain()
        #expect(server.title == "Trip")
        #expect(try await fixture.fake.copy.items.get(id)?.body == "first\nmore")
    }

    /// The copy can close and open again while a note opens. The window opens only on the copy it read.
    @Test func aNoteOpensNothingWhenTheCopyChangedWhileItWasRead() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let made = try await fixture.fake.copy.items.create(Draft(type: "core.note",
                                                                    properties: ["title": "Elsewhere", "body": "text"],
                                                                    tier: .library))
        try await fixture.drain()
        let id = try #require(made.itemId)
        try await fixture.heard(made.id)
        fixture.reads.queueAfter = { [fixture] in
            fixture.reads.queueAfter = nil
            fixture.settings.setup = .off
            try await waitUntil("the copy to close") { fixture.library.copy == nil }
            fixture.settings.setup = .feed
            try await waitUntil("the copy to open again") { fixture.library.copy != nil }
        }
        await fixture.workspace.openNote(id)
        #expect(fixture.workspace.documents.isEmpty)
        try await waitUntil("the copy to hydrate") { fixture.library.copy != nil && fixture.library.hasHydrated }
        await fixture.workspace.openNote(id)
        #expect(fixture.workspace.documents.contains { $0.marfaNoteID == id })
    }

    /// A draft can take on a note's writes while a window reads the note, because Marfa didn't take them. The note then
    /// doesn't open, so no write has two holders and no window shows their text as Marfa's.
    @Test func aNoteDoesNotOpenOnWritesADraftTookOnWhileTheNoteWasRead() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        // The draft can't be kept on disk, so its writes stay in the queue, held by the draft.
        try Data().write(to: fixture.workspace.recoveredDrafts.folder)
        fixture.fake.verdict = { _ in nil }
        let made = try await fixture.fake.copy.items.create(Draft(type: "core.note",
                                                                    properties: ["title": "Elsewhere", "body": "text"],
                                                                    tier: .library))
        let id = try #require(made.itemId)
        let row = try #require(try await fixture.fake.copy.items.get(id))
        let edit = try await fixture.fake.copy.items.update(id, Edit(properties: ["body": "text\nmore"],
                                                                     baseVersion: row.version))
        try #require(edit.dependsOn.contains(made.id))
        fixture.reads.queueAfter = { [fixture] in
            fixture.reads.queueAfter = nil
            fixture.fake.verdict = { $0.id == made.id ? .blocked(reason: .failingAlone) : nil }
            try await fixture.drain()
            try await fixture.heard(made.id)
            await fixture.library.recoveriesFinished()
        }
        await fixture.workspace.openNote(id)
        let draft = try #require(fixture.recovered.first)
        let held = try #require(draft.recoveredDraft?.writes)
        try #require(Set(held) == [made.id, edit.id])
        #expect(!fixture.workspace.documents.contains { $0.marfaNoteID == id })
        #expect(fixture.alerts.last == .noteChangeInDraft)
    }

    /// A note whose copy shows a write Marfa held back, which a draft holds only in memory, doesn't open: its window
    /// would show that text as the note's, and Marfa never took it. Once the person discards the draft and the write is
    /// withdrawn, the note opens as Marfa holds it, saved.
    @Test func aNoteDoesNotOpenWhileADraftHoldsAWriteMarfaHeldBack() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await fixture.serverItem("text")
        // The draft can't be kept on disk, so the held-back write stays in the queue until the person decides.
        try Data().write(to: fixture.workspace.recoveredDrafts.folder)
        fixture.fake.verdict = { _ in .blocked(reason: .failingAlone) }
        let row = try #require(try await fixture.fake.copy.items.get(id))
        let held = try await fixture.fake.copy.items.update(id, Edit(properties: ["body": "text\nheld back"],
                                                                     baseVersion: row.version))
        try await fixture.drain()
        try await fixture.heard(held.id)
        await fixture.library.recoveriesFinished()
        let draft = try #require(fixture.recovered.first)
        try #require(!draft.recoveredDraftOnDisk)
        try #require(try await fixture.fake.copy.items.get(id)?.body == "text\nheld back")

        await fixture.workspace.openNote(id)
        #expect(!fixture.workspace.documents.contains { $0.marfaNoteID == id },
                "a window showed held-back text as the note's")
        #expect(fixture.alerts.last == .noteChangeInDraft)

        draft.resolveUnsavedChanges = { .discard }
        await draft.closeFileWindow()
        await fixture.library.recoveriesFinished()
        try #require(try await fixture.queued().contains { $0.id == held.id } == false)
        await fixture.workspace.openNote(id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        #expect(window.text == "text")
        #expect(window.marfaHoldsText())
        #expect(!window.isDirty)
    }

    /// The person discards text Marfa refused for a spent key. Until the look through the queue withdraws that write,
    /// which needs the server, the copy's row still shows the discarded text, so the note doesn't open. Once it is
    /// withdrawn, the note opens without it, and nothing the window sends carries it.
    @Test func discardedTextNeverReachesMarfaThroughANoteWindow() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        fixture.fake.verdict = { $0.kind == .updateItem ? .blocked(reason: .keySpent) : .accepted }
        pad.text = "kept\nsecret"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.send()
        try await waitUntil("the pad to stop sending") { pad.marfaLink?.refused == true }
        await fixture.library.recoveriesFinished()
        let spent = try #require(fixture.updates(on: id).last)
        fixture.fake.verdict = { _ in nil }
        // The person opens the note after Discard settled the write and before the look withdraws it.
        var tried = false
        var openedEarly: PadDocument?
        fixture.reads.queueAfter = { [fixture] in
            guard fixture.settings.settledWrites.contains(spent.id), !tried else { return }
            tried = true
            fixture.reads.queueAfter = nil
            await fixture.workspace.openNote(id)
            openedEarly = fixture.workspace.documents.first { $0.marfaNoteID == id }
        }
        pad.resolveUnsavedChanges = { .discard }
        pad.newFile()
        try await waitUntil("the new draft to start") { !pad.isBusy }
        try await waitUntil("the person to try the note") { tried }
        #expect(openedEarly == nil, "the note opened on discarded text")
        #expect(fixture.alerts.last == .noteBeingWithdrawn)
        await fixture.library.recoveriesFinished()
        try #require(try await fixture.queued().contains { $0.id == spent.id } == false)

        await fixture.workspace.openNote(id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        #expect(window.text == "kept")
        let pause = ManualPause()
        window.marfaPause = pause
        window.text += "\nmine"
        pause.fire()
        _ = await window.marfaSending?.value
        fixture.fake.verdict = { _ in .accepted }
        try await fixture.drain()
        for write in fixture.fake.writes where write.verdict == .accepted {
            let body = write.body["properties"]?.object?["body"]?.string ?? ""
            #expect(!body.contains("secret"), "Marfa took discarded text in \(write.id): \(body)")
        }
        #expect(try await fixture.fake.copy.items.get(id)?.body == "kept\nmine")
    }

    /// The person discards text Marfa didn't take while Marfa can't be reached, so the look that follows can't withdraw
    /// the write, which needs the server, and it stays in the queue settled. Nothing else looks through the queue when
    /// the server answers again, so the library does it for as long as a settled write is left.
    @Test func settledWritesAreLookedAtAgainWhenTheServerAnswers() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        var looks = 0
        fixture.reads.queueAfter = { looks += 1 }
        var heard = 0
        let forward = fixture.library.onChange
        fixture.library.onChange = { change in
            heard += 1
            forward?(change)
        }
        func serverAnswers() async throws {
            let before = heard
            fixture.fake.send(Change(origin: .serverReachable, itemId: nil, edgeId: nil))
            fixture.fake.send(Change(origin: .queueDrained(DrainReport()), itemId: nil, edgeId: nil))
            try await waitUntil("the library to hear the server") { heard == before + 2 }
            await fixture.library.recoveriesFinished()
        }
        try await serverAnswers()
        #expect(looks == 0, "looked through the queue with nothing settled in it")
        fixture.settings.settledWrites = ["a write Marfa didn't take"]
        try await serverAnswers()
        #expect(looks > 0, "nothing looked through the queue when the server answered")
        // The look finds the write gone, so nothing is left to look for.
        #expect(fixture.settings.settledWrites.isEmpty)
        let seen = looks
        try await serverAnswers()
        #expect(looks == seen)
    }

    /// A closed window links to no note again, even if its link changes after it closed.
    @Test func aClosedWindowNeverHoldsANoteAgain() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let first = try await fixture.serverItem("first")
        let second = try await fixture.serverItem("second")
        await fixture.workspace.openNote(first)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == first })
        fixture.workspace.didClose(window)
        window.marfaLink?.earlier.insert(second)
        #expect(fixture.workspace.noteLinks.pad(linkedTo: second) == nil)
        await fixture.workspace.openNote(second)
        #expect(fixture.workspace.documents.contains { $0.marfaNoteID == second })
    }
}

/// Renaming a note sends a title only when the person changed it. A title PadPad didn't make stays as it is, with any
/// character, since only a file name has to be one the file system allows.
@MainActor
@Suite struct MarfaNoteTitleTests {
    private func window(titled title: String, in fixture: MarfaFixture) async throws -> (PadDocument, String) {
        let made = try await fixture.fake.copy.items.create(Draft(type: "core.note",
                                                                    properties: ["title": .string(title), "body": "text"],
                                                                    tier: .library))
        try await fixture.drain()
        let id = try #require(made.itemId)
        await fixture.workspace.openNote(id)
        let window = try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
        window.marfaPause = ManualPause()
        return (window, id)
    }

    @Test(arguments: ["Trip ", " Plan", "a:b", "a/b", "a:b ", "a/b "])
    func aTitleLeftAsItWasSendsNothing(_ title: String) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let (window, id) = try await window(titled: title, in: fixture)
        let before = fixture.fake.writes.count
        try #require(window.editableName == title)
        #expect(window.commitName(window.editableName))
        window.queueMarfaSend()
        _ = await window.marfaSending?.value
        #expect(fixture.fake.writes.count == before, "leaving the name as it was queued a write")
        #expect(window.error == nil)
        #expect(window.pendingName == nil)
        #expect(window.editableName == title)
        #expect(window.marfaHoldsText())
        #expect(try await fixture.fake.copy.items.get(id)?.title == title)
    }

    /// The draft in the name field, and the title it sends, trimmed.
    @Test(arguments: [("Plans: 2027/Q1 ", "Plans: 2027/Q1"), ("Trip", "Trip")])
    func aChangedTitleIsSentAsTyped(_ draft: String, _ typed: String) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let (window, id) = try await window(titled: "Trip ", in: fixture)
        #expect(window.commitName(draft))
        #expect(window.error == nil)
        #expect(window.editableName == typed)
        #expect(window.isDirty || !window.marfaHoldsText())
        window.queueMarfaSend()
        _ = await window.marfaSending?.value
        let update = try #require(fixture.updates(on: id).last)
        #expect(update.body["properties"]?.object?["title"]?.string == typed)
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(id)?.title == typed)
        #expect(try await fixture.fake.copy.items.get(id)?.body == "text")
    }

    @Test func anEmptyTitleIsAnError() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let (window, _) = try await window(titled: "Trip", in: fixture)
        let before = fixture.fake.writes.count
        #expect(!window.commitName("  "))
        // A note's name is its title in Marfa, not a file's name.
        #expect(window.error?.text == "Enter a title.")
        #expect(window.editableName == "Trip")
        window.queueMarfaSend()
        _ = await window.marfaSending?.value
        #expect(fixture.fake.writes.count == before)
    }

    /// A quick pad headed for Marfa is named as a note, before it has an item: with any character and at any length,
    /// as Marfa takes it, whether it is sent as it is typed or only when it is saved.
    @Test(arguments: [MarfaSetup.feed, .untilCleared])
    func aPadHeadedForMarfaIsNamedAsANoteBeforeItHasAnItem(_ setup: MarfaSetup) async throws {
        let fixture = try await MarfaFixture(setup: setup)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        try #require(pad.marfaLink == nil)
        let title = "Plans: 2027/Q1 " + String(repeating: "x", count: 300)
        #expect(pad.commitName(title))
        #expect(pad.error == nil)
        #expect(pad.editableName == title)
        #expect(pad.displayName == PadDocument.shownTitle(title))
        pad.text = "steps"
        if setup == .untilCleared {
            await pad.saveToMarfa()
        } else {
            fixture.pause.fire()
            await fixture.idle()
        }
        let create = try #require(fixture.creates.last)
        #expect(create.body["properties"]?.object?["title"]?.string == title)
    }

    /// A quick pad kept in Marfa can be titled with characters a file name can't hold. Saving it as a file uses the
    /// name Save would give it instead.
    @Test func aTitleThatCantBeAFileNameSavesUnderTheGeneratedName() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("text")
        #expect(pad.commitName("a: b"))
        #expect(pad.error == nil)
        let url = try pad.shareableURL(in: fixture.root)
        #expect(url.lastPathComponent != "a: b.md")
        #expect(!url.lastPathComponent.contains(":"))
    }
}

/// The title the server holds, as each write it takes leaves it.
final class TitleOnServer: Sendable {
    private let state: Mutex<String>

    init(_ title: String) { state = Mutex(title) }

    var title: String {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// A Marfa note has at most one open pad, so two pads never write over each other's text in one item.
@MainActor
@Suite struct MarfaOnePadPerNoteTests {
    /// The quick pad keeps its item while it shows rich text, so opening that note brings the quick pad forward.
    @Test func aNoteTheQuickPadKeepsInRichTextBringsTheQuickPadForward() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nquick")
        let listed = try #require(try await fixture.library.note(id))
        pad.replaceDraft(format: .rtf, text: "{\\rtf1 styled}")
        try #require(!pad.keepsInMarfa)
        await fixture.workspace.openNote(listed.id)
        #expect(fixture.workspace.documents.isEmpty)
        #expect(pad.marfaLink?.itemID == id)
        // Back in Markdown, the quick pad goes on in its item, and nothing else writes to it.
        pad.replaceDraft(format: .md, text: "Trip\nquick\nmore")
        fixture.pause.fire()
        await fixture.idle()
        #expect(fixture.creates.count == 1)
        #expect(fixture.updates(on: id).count == 1)
    }

    /// All Notes may stay open while Save to changes. While Save to is This Mac it opens nothing, and once Marfa is
    /// on again a note the quick pad goes on in brings the quick pad forward.
    @Test func allNotesOpensNothingWhileSaveToIsThisMac() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nquick")
        let other = try await fixture.serverItem("other")
        let listed = try #require(try await fixture.library.note(id))
        let otherListed = try #require(try await fixture.library.note(other))
        fixture.settings.setup = .off
        try await waitUntil("the copy to close") { fixture.library.copy == nil }
        await fixture.library.switching?.value
        await fixture.library.keptWritesDrained()
        await fixture.workspace.openNote(listed.id)
        await fixture.workspace.openNote(otherListed.id)
        #expect(fixture.workspace.documents.isEmpty)
        fixture.settings.setup = .feed
        try await waitUntil("the copy to hydrate") { fixture.library.copy != nil && fixture.library.hasHydrated }
        await fixture.idle()
        await fixture.workspace.openNote(listed.id)
        #expect(fixture.workspace.documents.isEmpty)
        #expect(pad.marfaLink?.itemID == id)
        pad.text += "\nafter"
        fixture.pause.fire()
        await fixture.idle()
        #expect(fixture.updates(on: id).count == 1)
    }

    /// A conflict puts the quick pad's text in a copy. When a window already shows that copy, the quick pad doesn't
    /// follow it: it says Marfa kept both and sends all of its text to a new item.
    @Test func aConflictCopyAnotherWindowShowsStartsANewItem() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("mine")
        let copy = try await fixture.serverItem("mine, conflicting")
        let copyListed = try #require(try await fixture.library.note(copy))
        await fixture.workspace.openNote(copyListed.id)
        let window = try #require(fixture.workspace.documents.first)
        fixture.fake.verdict = { $0.kind == .updateItem ? .conflicted(siblingId: copy, fields: ["body"]) : .accepted }
        pad.text = "mine, conflicting"
        fixture.pause.fire()
        await fixture.idle()
        try await fixture.drain()
        let update = try #require(fixture.updates(on: id).last)
        try await fixture.heard(update.id)
        #expect(pad.marfaLink?.itemID != copy)
        #expect(window.marfaLink?.itemID == copy)
        #expect(pad.error == PadDocument.keptBoth)
        fixture.fake.verdict = { _ in .accepted }
        fixture.pause.fire()
        await fixture.idle()
        let created = try #require(fixture.creates.last)
        #expect(created.itemId != copy)
        #expect(created.body["properties"]?.object?["body"]?.string == "mine, conflicting")
        #expect(pad.marfaLink?.itemID == created.itemId)
    }

    /// A conflict can leave a pad in rich text with no item, its text kept in a copy another window shows. That pad
    /// lets the copy forget answers about notes it never wrote to, and once it is kept in Marfa again it says Marfa
    /// kept both and sends its text to a new item.
    @Test func aPadLeftWithNoItemLetsOtherWindowsAnswersGo() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("mine")
        let copy = try await fixture.serverItem("mine, conflicting")
        let copyListed = try #require(try await fixture.library.note(copy))
        await fixture.workspace.openNote(copyListed.id)
        let window = try #require(fixture.workspace.documents.first)
        fixture.fake.verdict = { $0.kind == .updateItem && $0.itemId == id
            ? .conflicted(siblingId: copy, fields: ["body"]) : .accepted }
        pad.text = "mine, conflicting"
        fixture.pause.fire()
        await fixture.idle()
        pad.replaceDraft(format: .rtf, text: "{\\rtf1 styled}")
        try #require(!pad.keepsInMarfa)
        try await fixture.drain()
        let update = try #require(fixture.updates(on: id).last)
        try await fixture.heard(update.id)
        try #require(pad.marfaLink?.itemID == nil)
        #expect(window.marfaLink?.itemID == copy)

        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "mine, conflicting\nin the window"
        pause.fire()
        _ = await window.marfaSending?.value
        let edit = try #require(fixture.updates(on: copy).last)
        try await fixture.drain()
        try await fixture.heard(edit.id)
        try await waitUntil("the copy to forget the window's answered write") {
            try await !fixture.queued().contains { $0.id == edit.id }
        }

        pad.replaceDraft(format: .md, text: "mine, conflicting\nmore")
        fixture.pause.fire()
        await fixture.idle()
        #expect(pad.error == PadDocument.keptBoth)
        let created = try #require(fixture.creates.last)
        #expect(created.itemId != copy)
        #expect(created.body["properties"]?.object?["body"]?.string == "mine, conflicting\nmore")
        #expect(pad.marfaLink?.itemID == created.itemId)
    }

    /// One pad's look through the queue forgets a write only once every pad lets it go: here the quick pad's create,
    /// answered before the quick pad knows its item.
    @Test func aNoteWindowLeavesTheQuickPadsAnswersInTheQueue() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let other = try await fixture.serverItem("other")
        let otherListed = try #require(try await fixture.library.note(other))
        await fixture.workspace.openNote(otherListed.id)
        let window = try #require(fixture.workspace.documents.first)
        fixture.reads.writeAfter = { write in
            guard write.kind == .createItem else { return }
            fixture.reads.writeAfter = nil
            try await fixture.drain()
            _ = await window.reconcileWithMarfa()?.value
            await settleRunLoop()
            #expect(try await fixture.queued().contains { $0.id == write.id },
                    "the window forgot the quick pad's create before the quick pad heard it")
        }
        pad.text = "quick"
        fixture.pause.fire()
        await fixture.idle()
        #expect(fixture.reads.writeAfter == nil)
        #expect(pad.marfaHoldsText())
    }

    /// A note window saved as a file keeps its text there and lets go of the note, so opening the note opens it anew.
    @Test func aNoteWindowSavedAsAFileLetsGoOfTheNote() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let id = try await fixture.serverItem("noted")
        let listed = try #require(try await fixture.library.note(id))
        await fixture.workspace.openNote(listed.id)
        let window = try #require(fixture.workspace.documents.first)
        fixture.settings.setup = .off
        try await waitUntil("the copy to close") { fixture.library.copy == nil }
        await fixture.library.switching?.value
        await fixture.library.keptWritesDrained()
        window.save()
        #expect(window.url != nil)
        #expect(window.marfaLink == nil)
        #expect(window.marfaNoteID == nil)
        fixture.settings.setup = .feed
        try await waitUntil("the copy to hydrate") { fixture.library.copy != nil && fixture.library.hasHydrated }
        await fixture.workspace.openNote(listed.id)
        #expect(fixture.workspace.documents.count == 2)
        #expect(fixture.workspace.documents.last?.marfaNoteID == id)
    }

    /// Save on a quick pad that keeps its item while it shows rich text converts it, as changing its format does, and
    /// goes on in its item, where Saved says.
    @Test func saveOnALinkedRichTextPadConvertsAndGoesOnInItsItem() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nquick")
        pad.replaceDraft(format: .rtf, text: "{\\rtf1 styled}")
        pad.editorConversion = { _ in PadConversion(text: "Trip\nquick, styled", changes: []) }
        try #require(pad.savesToMarfa)
        await pad.saveToMarfa()
        #expect(pad.currentFormat == .md)
        #expect(pad.keepsInMarfa)
        #expect(pad.marfaLink?.itemID == id)
        #expect(fixture.creates.count == 1)
        let update = try #require(fixture.updates(on: id).last)
        #expect(update.body["properties"]?.object?["body"]?.string == "Trip\nquick, styled")
        #expect(pad.notice == "Saved to Marfa")
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(id)?.tier == .library)
    }
}

/// The copy's driver sends the queue; PadPad settles each drain's answers and decides what a stuck write shows.
@MainActor
@Suite struct MarfaDriverTests {
    /// The driver sends a write blocked on a spent key once more. Only when the key is spent again does the pad show
    /// the text Marfa didn't take.
    @Test(arguments: [false, true])
    func aWriteBlockedOnASpentKeyIsSentOnceMore(_ spentAgain: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        let tries = Mutex(0)
        fixture.fake.verdict = { write in
            guard write.kind == .updateItem else { return .accepted }
            let attempt = tries.withLock { tries in
                tries += 1
                return tries
            }
            return attempt == 1 || spentAgain ? .blocked(reason: .keySpent) : .accepted
        }
        pad.text = "kept\nmore"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.send()
        await fixture.library.recoveriesFinished()
        #expect(tries.withLock { $0 } == 2)
        let update = try #require(fixture.updates(on: id).last)
        if spentAgain {
            try await waitUntil("the pad to stop sending") { pad.marfaLink?.refused == true }
            #expect(pad.text == "kept\nmore")
        } else {
            try await fixture.heard(update.id)
            #expect(pad.marfaLink?.refused == false)
            #expect(try await fixture.queued().contains { $0.id == update.id } == false)
            #expect(!pad.isDirty)
        }
    }

    /// A write left blocked on a spent key at a quit is sent once more once the next launch's copy follows the server.
    @Test func aWriteLeftOnASpentKeyIsSentOnceMoreAtTheNextLaunch() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        fixture.fake.verdict = { $0.kind == .updateItem ? .blocked(reason: .keySpent) : .accepted }
        pad.text = "kept\nbefore the quit"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        let spent = try #require(fixture.updates(on: id).last)
        try await fixture.heard(spent.id)
        await fixture.library.recoveriesFinished()
        // Until the driver has sent it again, it is not a write Marfa didn't take.
        #expect(pad.marfaLink?.refused == false)
        #expect(await fixture.workspace.prepareToTerminate())
        fixture.fake.verdict = { _ in .accepted }
        let relaunched = try await MarfaFixture(setup: .feed, sends: true, relaunching: fixture)
        relaunched.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()), connection: .following))
        try await waitUntil("the write to be sent again") {
            relaunched.fake.writes.contains { $0.id == spent.id && $0.verdict == .accepted }
        }
        try await waitUntil("the answer to leave the queue") {
            try await relaunched.queued().contains { $0.id == spent.id } == false
        }
        await relaunched.library.recoveriesFinished()
        #expect(relaunched.recovered.isEmpty)
    }

    /// Answers PadPad never heard before a quit stay answered at the next launch: nothing is sent twice, shown again or
    /// counted as unsent.
    @Test func answeredWritesLeftAtAQuitAreNeverSentAgain() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.gate.holding = true
        pad.text = "answered before the quit"
        fixture.pause.fire()
        await fixture.idle()
        // The pad also reads answers from the queue when the copy changes, so it hears none of the copy's changes.
        fixture.library.onChange = nil
        try await fixture.drain()
        let create = try #require(fixture.creates.last)
        #expect(create.verdict == .accepted)
        #expect(try await fixture.queued().contains { $0.id == create.id })
        #expect(await fixture.workspace.prepareToTerminate())
        let relaunched = try await MarfaFixture(setup: .feed, sends: true, relaunching: fixture)
        await relaunched.library.recoveriesFinished()
        relaunched.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()), connection: .following))
        _ = await relaunched.library.driver?.sendNow()
        await relaunched.library.recoveriesFinished()
        #expect(relaunched.creates.count == 1)
        #expect(relaunched.recovered.isEmpty)
        #expect(try await relaunched.fake.copy.items.get(try #require(create.itemId))?.body == "answered before the quit")
        var asked = false
        #expect(await relaunched.library.signOut { _ in
            asked = true
            return false
        } == .signedOut)
        #expect(!asked)
    }

    /// A write queued just before a quit stays in the store, and the driver sends it once the next launch's copy
    /// follows the server.
    @Test func aWriteWaitingAtAQuitIsSentAtTheNextLaunch() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.pad.text = "typed just before quitting"
        #expect(await fixture.workspace.prepareToTerminate())
        let create = try #require(fixture.creates.last)
        #expect(create.verdict == nil)
        let relaunched = try await MarfaFixture(setup: .feed, sends: true, relaunching: fixture)
        relaunched.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()), connection: .following))
        try await waitUntil("the write to be sent") {
            relaunched.fake.writes.contains { $0.id == create.id && $0.verdict == .accepted }
        }
        await relaunched.library.recoveriesFinished()
        #expect(relaunched.recovered.isEmpty)
    }

    /// The sign-in is refused, so the driver stops sending. A new sign-in opens the copy with a new driver, which sends
    /// what waited.
    @Test func aRefusedKeyThenANewSignInSendsWhatWaited() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.fake.verdict = { _ in .blocked(reason: .credentialRefused) }
        pad.text = "waiting for a sign-in"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let create = try #require(fixture.creates.last)
        try await fixture.drain()
        fixture.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()),
                                           connection: .keyRefused(.unauthorized(code: "unauthorized", message: "",
                                                                                 server: nil))))
        try await waitUntil("the sign-in to be refused") { fixture.library.problem == .signedOut }
        try await fixture.heard(create.id)
        let refused = try #require(fixture.library.driver)
        // A refused sign-in is no longer kept, so signing in again asks the browser.
        fixture.signIns.use(nil)
        fixture.fake.verdict = { _ in .accepted }
        try await fixture.library.signInWithBrowser(to: try #require(fixture.settings.serverURL))
        #expect(fixture.signIns.browserSignIns == 1)
        _ = await fixture.library.workingCopy()
        let driver = try #require(fixture.library.driver)
        #expect(driver !== refused)
        #expect(fixture.library.problem == nil)
        try await fixture.send()
        try await waitUntil("the write to be sent") {
            fixture.fake.writes.contains { $0.id == create.id && $0.verdict == .accepted }
        }
        try await fixture.heard(create.id)
        #expect(pad.marfaLink?.waitingForSignIn.isEmpty != false)
        #expect(pad.marfaWideMessage == nil)
    }

    /// Signing out waits for a drain the driver is running, so its answers reach the pad before the copy closes.
    @Test func signingOutDuringADrainLetsItsAnswersReachThePad() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "sent as the sign-out starts"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let create = try #require(fixture.creates.last)
        let sending = try await startDrain(in: fixture)
        let asked = Mutex(false)
        let signingOut = Task {
            await fixture.library.signOut { _ in
                asked.withLock { $0 = true }
                return true
            }
        }
        await Task.yield()
        #expect(fixture.signIns.signOuts == 0)
        #expect(fixture.library.isSignedIn)
        fixture.drainGate.open()
        #expect(await signingOut.value == .signedOut)
        _ = await sending.value
        #expect(fixture.answers.contains(create.id))
        #expect(!asked.withLock { $0 })
        #expect(fixture.signIns.signOuts == 1)
        #expect(fixture.store.removed)
    }

    /// Turning Marfa off waits for a drain the driver is running, so its answers reach the pad before the copy closes.
    @Test func turningMarfaOffDuringADrainLetsItsAnswersReachThePad() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "sent as Marfa turns off"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let create = try #require(fixture.creates.last)
        let sending = try await startDrain(in: fixture)
        fixture.settings.setup = .off
        await Task.yield()
        #expect(fixture.library.copy != nil)
        fixture.drainGate.open()
        await fixture.library.switching?.value
        _ = await sending.value
        #expect(fixture.library.copy == nil)
        #expect(fixture.answers.contains(create.id))
        #expect(fixture.fake.writes.contains { $0.id == create.id && $0.verdict == .accepted })
        #expect(pad.text == "sent as Marfa turns off")
        #expect(fixture.recovered.isEmpty)
    }

    /// A write blocked on a spent key that PadPad settled is never sent, though the driver hasn't released it yet: not
    /// by a drain before the look through the queue withdraws it, and not by the next launch's driver while the server
    /// can't be reached, which needs the server to withdraw it.
    @Test(arguments: [false, true])
    func aSettledWriteOnASpentKeyIsNeverSent(_ relaunching: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        fixture.fake.verdict = { $0.kind == .updateItem ? .blocked(reason: .keySpent) : .accepted }
        pad.text = "kept\ndiscarded"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        let spent = try #require(fixture.updates(on: id).last)
        try await fixture.heard(spent.id)
        fixture.fake.verdict = { _ in .accepted }
        // The person discards the text, and the look through the queue can't withdraw the write yet.
        fixture.reads.queueAfter = { throw MarfaError.network(message: "offline") }
        pad.text = "kept"
        #expect(fixture.library.settle([spent.id], because: .discarded) == [spent.id])
        var current = fixture
        if relaunching {
            #expect(await fixture.workspace.prepareToTerminate())
            current = try await MarfaFixture(setup: .feed, sends: true, readsQueue: false, relaunching: fixture)
            current.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()), connection: .following))
            _ = try await #require(current.library.driver).sendNow()
        } else {
            try await current.send()
        }
        #expect(!current.fake.writes.contains { $0.id == spent.id && $0.verdict == .accepted })
        let driver = try #require(current.library.driver)
        #expect(driver.standings(of: try await current.queued())[spent.id] == .blocked(.keySpent))
        current.reads.queueAfter = nil
        current.library.recoverSoon()
        await current.library.recoveriesFinished()
        #expect(try await current.queued().contains { $0.id == spent.id } == false)
        #expect(!current.fake.writes.contains { $0.id == spent.id && $0.verdict == .accepted })
        #expect(current.recovered.isEmpty)
    }

    /// A fill the driver runs by itself that Marfa forbids says the type isn't allowed, as one PadPad asks for does.
    @Test func aForbiddenFillTheDriverRanSaysTheTypeIsNotAllowed() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let forbidden = MarfaError.forbidden(code: "forbidden", message: "", server: nil)
        fixture.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()), connection: .needsHydration(forbidden)))
        try await waitUntil("the problem to show") { fixture.library.problem == .typeNotAllowed }
        #expect(fixture.pad.error == PadMarfaProblem.typeNotAllowed.message)
    }

    /// Lets the held driver drain, and returns once the drain waits at the gate before PadPad settles it.
    private func startDrain(in fixture: MarfaFixture) async throws -> Task<SyncCounts, Never> {
        let driver = try #require(fixture.library.driver)
        fixture.drainGate.arm()
        driver.resume()
        let sending = Task { await driver.sendNow() }
        try await waitUntil("the drain to reach the gate") { fixture.drainGate.entered }
        return sending
    }
}

@MainActor
@Suite struct MarfaSignOutTests {
    @Test func signingOutWithUnsentChangesAsksFirstAndKeepsThemWhenDeclined() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        try await fixture.queueUnsent(pads: 2)
        var asked: [Int] = []
        let result = await fixture.library.signOut { pads in
            asked.append(pads)
            return false
        }
        #expect(result == .kept)
        #expect(asked == [2])
        #expect(fixture.signIns.signOuts == 0)
        #expect(!fixture.store.removed)
        #expect(fixture.library.isSignedIn)
        #expect(await fixture.library.workingCopy() != nil)
    }

    @Test func signingOutRemovesExactlyTheWritesShownAndKeepsThePadAsADraft() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "unsent"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let result = await fixture.library.signOut { _ in true }
        #expect(result == .signedOut)
        #expect(fixture.signIns.signOuts == 1)
        #expect(fixture.store.removed)
        #expect(!fixture.library.isSignedIn)
        #expect(pad.marfaLink == nil)
        #expect(!pad.keepsInMarfa)
        #expect(pad.text == "unsent")
        #expect(pad.isDirty)
    }

    @Test func signingOutWithNothingUnsentAsksNothing() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        var asked = false
        let result = await fixture.library.signOut { _ in
            asked = true
            return false
        }
        #expect(result == .signedOut)
        #expect(!asked)
        #expect(fixture.store.removed)
    }

    @Test func aFailedSignOutReopensTheCopyWithEveryWrite() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.signIns.failSignOut = true
        let result = await fixture.library.signOut { _ in true }
        #expect(result == .failed)
        #expect(!fixture.store.removed)
        #expect(fixture.library.isSignedIn)
        #expect(await fixture.library.workingCopy() != nil)
    }

    @Test func resetAppStopsWhenThePersonKeepsUnsentChanges() async throws {
        let fixture = try await MarfaFixture(setup: .library)
        defer { fixture.cleanUp() }
        try await fixture.queueUnsent(pads: 1)
        await fixture.workspace.resetApp()
        #expect(fixture.alerts.alerts == [.signOutUnsent(pads: 1)])
        #expect(fixture.settings.setup == .library)
        #expect(fixture.signIns.signOuts == 0)
        #expect(fixture.workspace.resetError == nil)
    }

    @Test func resetSignsOutAndRestoresEveryMarfaSetting() async throws {
        let fixture = try await MarfaFixture(setup: .library, type: "core.journal")
        defer { fixture.cleanUp() }
        fixture.settings.setTags(["inbox"])
        try fixture.settings.setProperties(json: #"{"project": "alpha"}"#)
        let result = await fixture.library.reset { _ in true }
        #expect(result == .signedOut)
        #expect(fixture.signIns.signOuts == 1)
        let reread = PadMarfaSettings(defaults: fixture.defaults)
        for settings in [fixture.settings, reread] {
            #expect(settings.setup == .off)
            #expect(settings.server.isEmpty)
            #expect(settings.type == "core.note")
            #expect(settings.tags.isEmpty)
            #expect(settings.properties.isEmpty)
        }
    }

    @Test func signOutMessageCountsPads() {
        #expect(PadAlert.signOutUnsent(pads: 1).message.hasPrefix("Changes to 1 pad haven’t"))
        #expect(PadAlert.signOutUnsent(pads: 3).message.hasPrefix("Changes to 3 pads haven’t"))
    }
}

@Suite struct MarfaSignInTests {
    private let address = URL(string: "https://marfa.example.com")!

    @Test func aKeptSignInGivesItsServerAndScopes() throws {
        let memory = MemoryKeychain()
        let signIns = SystemPadSignIns(bundleIdentifier: "test.pad", keychain: memory.keychain, anchor: { nil })
        #expect(try signIns.server(at: address) == nil)
        #expect(try signIns.scopes(at: address) == nil)
        _ = try memory.signIn(to: address, service: "test.pad", scopes: ["core.note:write", "offline_access"])
        #expect(try signIns.server(at: address)?.url == address)
        #expect(try signIns.scopes(at: address) == ["core.note:write", "offline_access"])
        // Another build's keychain service never sees it.
        let other = SystemPadSignIns(bundleIdentifier: "test.pad.dev", keychain: memory.keychain, anchor: { nil })
        #expect(try other.server(at: address) == nil)
    }

    /// `MARFA_API_URL` and `MARFA_API_KEY` stand in for the sign-in to that server, and PadPad never reads or writes the
    /// keychain while they are set.
    @MainActor
    @Test func aKeyInTheEnvironmentStandsInForTheSignInWithoutTheKeychain() async throws {
        let memory = MemoryKeychain()
        _ = try memory.signIn(to: address, service: "test.pad", scopes: ["core.note:write"])
        let readsBefore = memory.reads
        let signIns = SystemPadSignIns(bundleIdentifier: "test.pad", keychain: memory.keychain,
                                       environment: ["MARFA_API_URL": "https://marfa.example.com/", "MARFA_API_KEY": "key"],
                                       anchor: { nil })
        #expect(signIns.usesKey)
        let server = try #require(try signIns.server(at: address))
        #expect(server.key == "key")
        #expect(try signIns.scopes(at: address) == nil)
        #expect(try signIns.server(at: URL(string: "https://other.example.com")!) == nil)
        #expect(try await signIns.signOut(of: address) == .nothingKept)
        await #expect(throws: PadSignInOutcome.keyOnly) {
            try await signIns.signInWithBrowser(to: URL(string: "https://other.example.com")!, scopes: ["core.note:write"])
        }
        await #expect(throws: PadSignInOutcome.keyOnly) {
            _ = try await signIns.startCodeSignIn(to: URL(string: "https://other.example.com")!, scopes: ["core.note:write"])
        }
        #expect(memory.reads == readsBefore, "the keychain was read while a key was set")
        // The kept sign-in is still there for a run without the key.
        let kept = SystemPadSignIns(bundleIdentifier: "test.pad", keychain: memory.keychain, environment: [:], anchor: { nil })
        #expect(!kept.usesKey)
        #expect(try kept.scopes(at: address) == ["core.note:write"])
    }

    /// A key named only in part never falls back to the keychain.
    @Test func aKeyNamedInPartNeverReadsTheKeychain() throws {
        let memory = MemoryKeychain()
        let signIns = SystemPadSignIns(bundleIdentifier: "test.pad", keychain: memory.keychain,
                                       environment: ["MARFA_API_URL": "https://marfa.example.com"], anchor: { nil })
        #expect(!signIns.usesKey)
        #expect(throws: (any Error).self) { try signIns.server(at: address) }
        #expect(throws: (any Error).self) { try signIns.scopes(at: address) }
        #expect(memory.reads == 0)
    }

    @Test func theRedirectFollowsTheBundleIdentifier() {
        #expect(SystemPadSignIns(bundleIdentifier: "me.cyzr.pad", keychain: MemoryKeychain().keychain).redirectAddress
            == "me.cyzr.pad:/signed-in")
        #expect(SystemPadSignIns(bundleIdentifier: "me.cyzr.pad.dev", keychain: MemoryKeychain().keychain).redirectAddress
            == "me.cyzr.pad.dev:/signed-in")
    }

    @Test func aGrantThatLacksTheTypeIsDetected() {
        #expect(!SystemPadSignIns.lacks("core.note", in: ["core.note:write"]))
        #expect(SystemPadSignIns.lacks("core.journal", in: ["core.note:write"]))
        #expect(SystemPadSignIns.lacks("core.note", in: ["core.note:read"]))
        #expect(!SystemPadSignIns.lacks("core.journal", in: ["core.*:write"]))
        #expect(!SystemPadSignIns.lacks("app.x.note", in: ["*:write"]))
        #expect(SystemPadSignIns.types(in: ["core.note:write", "metadata.types:read", "offline_access", "core.*:read"])
            == ["core.note"])
    }

    @MainActor
    @Test func theLibraryReportsAGrantThatLacksTheChosenType() throws {
        let memory = MemoryKeychain()
        _ = try memory.signIn(to: address, service: "test.pad", scopes: ["core.note:write"])
        let defaults = try #require(UserDefaults.tracked(suiteName: "pad-marfa-grant-\(UUID().uuidString)"))
        let settings = PadMarfaSettings(defaults: defaults)
        settings.server = address.absoluteString
        let library = PadMarfaLibrary(settings: settings,
                                      signIns: SystemPadSignIns(bundleIdentifier: "test.pad", keychain: memory.keychain))
        #expect(!library.grantLacksType)
        #expect(library.heldTypes == ["core.note"])
        settings.setType("core.journal")
        #expect(library.grantLacksType)
        #expect(library.heldTypes == ["core.journal", "core.note"])
    }

    @Test func signInFailuresMapToPadPadsOwnCases() {
        #expect(PadSignInOutcome(CancellationError()) == .canceled)
        #expect(PadSignInOutcome(SignInError.denied) == .denied)
        #expect(PadSignInOutcome(SignInError.refused(code: "http_404", message: "")) == .notMarfa)
        #expect(PadSignInOutcome(SignInError.refused(code: "invalid_client", message: "")) == .refused)
        #expect(PadSignInOutcome(URLError(.notConnectedToInternet)) == .unreachable)
        #expect(PadSignInOutcome(PadSignInOutcome.expired) == .expired)
    }
}

@MainActor
@Suite struct MarfaConflictTests {
    @Test func anAnswerDuringASendsReadSendsTheTextToMarfasCopyInstead() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let copy = try await fixture.serverItem("edit 1")
        let id = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? nil : .accepted }
        pad.text = "edit 1"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(fixture.updates(on: id).count == 1)
        fixture.reads.after = { read in
            guard read == id else { return }
            fixture.reads.after = nil
            fixture.fake.verdict = { $0.kind == .updateItem ? .conflicted(siblingId: copy, fields: ["body"]) : .accepted }
            try await fixture.drain()
            try await waitUntil("the pad to follow Marfa's copy") { pad.marfaLink?.itemID == copy }
        }
        pad.text = "edit 2"
        fixture.pause.fire()
        await fixture.idle()
        // The send to the original stopped; the pad read Marfa's copy and sends its text there.
        #expect(fixture.updates(on: id).count == 1)
        #expect(pad.marfaLink?.itemID == copy)
        #expect(pad.marfaLink?.awaitingCopy == false)
        #expect(pad.isDirty)
        #expect(fixture.pause.isWaiting)
        fixture.fake.verdict = { _ in .accepted }
        fixture.pause.fire()
        await fixture.idle()
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(copy)?.body == "edit 2")
        #expect(!pad.isDirty)
    }

    @Test func anAnswerDuringAReconcileMovesThePadToMarfasCopy() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let copy = try await fixture.serverItem("edit 1")
        let id = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? nil : .accepted }
        pad.text = "edit 1"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        fixture.reads.after = { read in
            guard read == id else { return }
            fixture.reads.after = nil
            fixture.fake.verdict = { $0.kind == .updateItem ? .conflicted(siblingId: copy, fields: ["body"]) : .accepted }
            try await fixture.drain()
            try await waitUntil("the pad to follow Marfa's copy") { pad.marfaLink?.itemID == copy }
        }
        _ = await pad.reconcileWithMarfa()?.value
        await fixture.idle()
        #expect(pad.marfaLink?.itemID == copy)
        #expect(pad.marfaLink?.awaitingCopy == false)
        #expect(pad.text == "edit 1")
        #expect(!pad.isDirty)
    }

    @Test func aSecondConflictOnTheOriginalMovesThePadToTheNewerCopy() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let first = try await fixture.serverItem("edit 1")
        let second = try await fixture.serverItem("edit 2")
        let id = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? nil : .accepted }
        // Each edit renames the pad too, so the later edit doesn't only continue the conflicted body, which the fake
        // can't model.
        for text in ["edit 1", "edit 2"] {
            pad.text = text
            try #require(pad.rename(to: text))
            fixture.pause.fire()
            _ = await pad.marfaSending?.value
        }
        let queued = fixture.updates(on: id)
        try #require(queued.count == 2)
        let firstWrite = queued[0].id
        fixture.fake.verdict = { write in
            guard write.kind == .updateItem else { return .accepted }
            return .conflicted(siblingId: write.id == firstWrite ? first : second, fields: ["body"])
        }
        try await fixture.drain()
        try await waitUntil("both answers to reach the pad") { queued.allSatisfy { fixture.answers.contains($0.id) } }
        await fixture.idle()
        #expect(pad.marfaLink?.itemID == second)
        #expect(pad.marfaLink?.awaitingCopy == false)
        #expect(!pad.isDirty)
        #expect(pad.error == PadDocument.keptBoth)
    }

    /// The reviewer's case: the server answered the pad's write with a conflict and took another device's change,
    /// but the pad hears the answers late. It follows the copy from the queue, never the other device's text.
    /// The core moves an edit that continues a conflicted one onto the copy the conflict made (marfa#3692), which the
    /// fake refuses to model, so the queue read stands in for it. The pad's text counts as safe on the copy once a read
    /// shows the edit there.
    @Test func anEditTheCoreMovedOntoAConflictsCopyCountsThere() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let copy = try await fixture.serverItem("two")
        let id = try await fixture.createSent("one")
        fixture.fake.verdict = { _ in nil }
        for text in ["two", "three"] {
            pad.text = text
            fixture.pause.fire()
            await fixture.idle()
        }
        let updates = fixture.updates(on: id)
        try #require(updates.count == 2)
        let (first, second) = (updates[0].id, updates[1].id)
        fixture.reads.queueShows = { write in
            var shown = write
            if write.id == first { shown.verdict = .conflicted(siblingId: copy, fields: ["body"]) }
            if write.id == second { shown.itemId = copy }
            return shown
        }
        let library = fixture.library
        let working = try #require(await library.workingCopy())
        _ = try await library.queuedWrites(in: working)
        let link = try #require(pad.marfaLink)
        let fields = try #require(link.fields)
        #expect(library.latest(on: copy, among: link.writes, fields: fields)?.body == "three")
        #expect(library.latest(on: id, among: link.writes, fields: fields)?.body == "one")
    }

    @Test func aConflictNotYetHeardIsFollowedInsteadOfAnotherDevicesText() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let copy = try await fixture.serverItem("edit 1")
        let id = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? nil : .accepted }
        pad.text = "edit 1"
        fixture.pause.fire()
        await fixture.idle()
        let mine = try #require(fixture.updates(on: id).last)
        fixture.gate.holding = true
        fixture.fake.verdict = { $0.id == mine.id ? .conflicted(siblingId: copy, fields: ["body"]) : .accepted }
        try await fixture.editElsewhere(id, body: "theirs", title: "theirs")
        #expect(try await fixture.fake.copy.items.get(id)?.body == "theirs")
        _ = await pad.reconcileWithMarfa()?.value
        await fixture.idle()
        #expect(pad.text == "edit 1")
        #expect(!pad.isDirty)
        #expect(pad.marfaLink?.itemID == copy)
        #expect(pad.marfaLink?.awaitingCopy == false)
        #expect(pad.error == PadDocument.keptBoth)
        #expect(fixture.updates(on: copy).isEmpty)
        #expect(try await fixture.fake.copy.items.get(copy)?.body == "edit 1")
        // Hearing the answers now changes nothing: each is acted on once.
        try await fixture.releaseAnswers()
        await fixture.idle()
        #expect(pad.text == "edit 1")
        #expect(pad.marfaLink?.itemID == copy)
        #expect(!fixture.pause.isWaiting)
        #expect(fixture.updates(on: copy).isEmpty)
        try await waitUntil("the copy to forget the handled write") {
            try await !fixture.queued().contains { $0.id == mine.id }
        }
    }

    @Test func aPadDoesNotReloadAnotherDevicesTextWhileItsOwnWriteIsUnanswered() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? nil : .accepted }
        pad.text = "edit 1"
        fixture.pause.fire()
        await fixture.idle()
        let mine = try #require(fixture.updates(on: id).last)
        fixture.fake.verdict = { $0.id == mine.id ? nil : .accepted }
        try await fixture.editElsewhere(id, body: "theirs")
        _ = await pad.reconcileWithMarfa()?.value
        await fixture.idle()
        #expect(pad.text == "edit 1")
        #expect(!pad.isDirty)
        #expect(pad.marfaLink?.itemID == id)
    }

    @Test func adoptingMarfasCopySendsTheTextTypedSince() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let copy = try await fixture.serverItem("edit 1")
        fixture.reads.hidden = [copy]
        _ = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? .conflicted(siblingId: copy, fields: ["body"]) : .accepted }
        pad.text = "edit 1"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        try await waitUntil("the pad to follow Marfa's copy") { pad.marfaLink?.itemID == copy }
        fixture.fake.verdict = { _ in .accepted }
        // Typed while the copy hasn't read Marfa's copy, so nothing is sent yet.
        pad.text = "edit 2"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(fixture.updates(on: copy).isEmpty)
        #expect(pad.isDirty)
        fixture.reads.hidden = []
        fixture.fake.send(Change(origin: .server(event: "item.created", cursor: "2"), itemId: copy, edgeId: nil))
        try await waitUntil("the pad to adopt Marfa's copy") { pad.marfaLink?.awaitingCopy == false }
        #expect(fixture.pause.isWaiting)
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let update = try #require(fixture.updates(on: copy).last)
        #expect(update.baseVersion == 1)
        try await fixture.drain()
        #expect(fixture.updates(on: copy).last?.verdict == .accepted)
        #expect(try await fixture.fake.copy.items.get(copy)?.body == "edit 2")
        #expect(!pad.isDirty)
    }
}

@MainActor
@Suite struct MarfaToFileTests {
    @Test func copyPathSavesAPadKeptInMarfaAsAFileAndStopsSending() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("kept")
        #expect(!pad.isDirty)
        #expect(pad.canCopyPath)
        pad.copyFilePath()
        let url = try #require(pad.url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "kept")
        expectStoppedSending(fixture)
    }

    @Test func shareOffersSaveAsForAPadKeptInMarfa() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("kept")
        try #require(!pad.isDirty)
        #expect(pad.offersSaveAs)
        let picker = NSSharingServicePicker(items: [URL(filePath: "/tmp/example.md")])
        let services = pad.sharePickerDelegate().sharingServicePicker(picker, sharingServicesForItems: [],
                                                                      proposedSharingServices: [])
        #expect(services.map(\.title) == ["Save As…"])
    }

    /// Save As from Share takes the same path.
    @Test(arguments: [false, true])
    func saveAsSavesAPadKeptInMarfaAsAFileAndStopsSending(fromShare: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("kept")
        await pad.saveAs(continuingFromShare: fromShare)
        let url = try #require(pad.url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "kept")
        expectStoppedSending(fixture)
    }

    @Test func saveAsCancelsTheSendTypingLeft() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        pad.text = "kept, more"
        #expect(fixture.pause.isWaiting)
        await pad.saveAs()
        let url = try #require(pad.url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "kept, more")
        #expect(!fixture.pause.isWaiting)
        #expect(fixture.updates(on: id).isEmpty)
    }

    @Test func aSendInFlightWhenThePadBecomesAFileSendsNothing() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        fixture.reads.before = { read in
            guard read == id else { return }
            fixture.reads.before = nil
            await pad.saveAs()
        }
        pad.text = "kept, more"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(pad.url != nil)
        #expect(fixture.updates(on: id).isEmpty)
        #expect(!pad.isDirty)
        #expect(pad.error == nil)
    }

    nonisolated static let answers: [Verdict] = [
        .refused(Refusal(reason: "refused", code: "invalid_properties")),
        .conflicted(siblingId: "kept-copy", fields: ["body"]),
        .conflicted(siblingId: nil, fields: ["body"]),
    ]

    @Test(arguments: answers)
    func anAnswerAfterThePadBecameAFileChangesNothing(_ verdict: Verdict) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        fixture.fake.verdict = { $0.kind == .updateItem ? nil : .accepted }
        pad.text = "kept, more"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let write = try #require(fixture.updates(on: id).last)
        await pad.saveAs()
        try #require(pad.url != nil)
        fixture.fake.verdict = { $0.kind == .updateItem ? verdict : .accepted }
        try await fixture.drain()
        try await waitUntil("the answer to reach the pad") { fixture.answers.contains(write.id) }
        await fixture.library.recoveriesFinished()
        #expect(pad.error == nil)
        #expect(!pad.isDirty)
        #expect(pad.text == "kept, more")
        #expect(pad.marfaLink == nil)
        // The text is in the file, so nothing comes back as a draft.
        #expect(fixture.recovered.isEmpty)
    }

    @Test func aDeleteReadAfterThePadBecameAFileChangesNothing() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        fixture.reads.before = { read in
            guard read == id else { return }
            fixture.reads.before = nil
            await pad.saveAs()
            _ = try await fixture.fake.copy.items.delete(id)
            try await fixture.drain()
        }
        _ = await pad.reconcileWithMarfa()?.value
        #expect(try await fixture.fake.copy.items.get(id) == nil)
        #expect(pad.url != nil)
        #expect(pad.error == nil)
        #expect(!pad.isDirty)
    }

    @Test func anotherDevicesChangeReadAfterThePadBecameAFileLeavesTheFile() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("mine")
        // The pad reads the change only in the reconcile below.
        fixture.gate.holding = true
        try await fixture.editElsewhere(id, body: "theirs")
        fixture.reads.before = { read in
            guard read == id else { return }
            fixture.reads.before = nil
            await pad.saveAs()
        }
        _ = await pad.reconcileWithMarfa()?.value
        let url = try #require(pad.url)
        #expect(pad.text == "mine")
        #expect(!pad.isDirty)
        #expect(try String(contentsOf: url, encoding: .utf8) == "mine")
    }

    private func expectStoppedSending(_ fixture: MarfaFixture) {
        let pad = fixture.pad
        #expect(pad.marfaLink == nil)
        #expect(!pad.keepsInMarfa)
        let before = fixture.fake.writes.count
        pad.text += ", then a file"
        #expect(!fixture.pause.isWaiting)
        #expect(pad.queueMarfaSend() == nil)
        #expect(fixture.fake.writes.count == before)
    }
}

@MainActor
@Suite struct MarfaLibraryTests {
    @Test func offWithUnsentWritesOpensTheStoreOnlyToSendThem() async throws {
        let fixture = try await MarfaFixture(setup: .off, unsent: (pads: 1, writes: 2))
        defer { fixture.cleanUp() }
        try await waitUntil("the store to close after sending") {
            do {
                _ = try await fixture.fake.copy.queue.all()
                return false
            } catch {
                return true
            }
        }
        #expect(fixture.log.all == ["unsent", "open", "drain"])
        #expect(fixture.library.copy == nil)
        #expect(!fixture.library.hasHydrated)
        #expect(await fixture.library.workingCopy() == nil)
        #expect(!fixture.pad.keepsInMarfa)
    }

    @Test func offWithNothingUnsentOpensNothing() async throws {
        let fixture = try await MarfaFixture(setup: .off)
        defer { fixture.cleanUp() }
        try await waitUntil("the library to read the store") { fixture.log.all.contains("unsent") }
        #expect(fixture.log.all == ["unsent"])
        #expect(fixture.library.isSignedIn)
        #expect(await fixture.library.workingCopy() == nil)
    }

    @Test func turningMarfaOnStartsTheLibrary() async throws {
        let fixture = try await MarfaFixture(setup: .off)
        defer { fixture.cleanUp() }
        try await waitUntil("the library to read the store") { fixture.log.all.contains("unsent") }
        fixture.settings.setup = .feed
        try await waitUntil("the copy to hydrate") { fixture.library.hasHydrated }
        #expect(fixture.log.all.first == "unsent")
        #expect(fixture.log.count("open") == 1)
        #expect(fixture.log.count("hydrate") == 1)
        let pad = fixture.pad
        #expect(pad.keepsInMarfa)
        pad.text = "on"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(fixture.creates.count == 1)
    }

    @Test func turningMarfaOffStopsFollowing() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.settings.setup = .off
        try await waitUntil("the copy to close") { fixture.library.copy == nil && fixture.log.all.last == "unsent" }
        await fixture.library.switching?.value
        #expect(fixture.library.isSignedIn)
        #expect(!fixture.pad.keepsInMarfa)
        #expect(fixture.log.count("open") == 1)
        #expect(fixture.log.count("hydrate") == 1)
        await #expect(throws: MarfaError.self) { try await fixture.fake.copy.queue.all() }
    }

    @Test func turningMarfaOffLeavesAPadKeptThereAsALocalDraft() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("kept")
        #expect(!pad.isDirty)
        let id = try #require(pad.marfaLink?.itemID)
        fixture.settings.setup = .off
        #expect(!pad.keepsInMarfa)
        #expect(pad.marfaLink?.itemID == id)
        #expect(pad.text == "kept")
        #expect(pad.isDirty)
        #expect(pad.canSave)
        // It clears as a local draft does, after saying so, never as a pad Marfa holds.
        pad.drafts.explainedClearing = false
        let start = Date(timeIntervalSince1970: 1_790_113_017)
        pad.close(now: start)
        pad.showCurrent(now: start.addingTimeInterval(901))
        #expect(pad.text == "kept")
        #expect(fixture.alerts.alerts == [.draftKept(clearing: pad.drafts.clearingDescription)])
    }

    /// Turns Marfa off, then runs `whileOff` on the fake, which stays open, then turns Marfa on again.
    private func offAndOn(_ fixture: MarfaFixture, whileOff: () async throws -> Void = {}) async throws {
        fixture.settings.setup = .off
        try await waitUntil("the copy to close") { fixture.library.copy == nil }
        await fixture.library.switching?.value
        await fixture.library.keptWritesDrained()
        try await whileOff()
        fixture.settings.setup = .feed
        try await waitUntil("the copy to hydrate") { fixture.library.copy != nil && fixture.library.hasHydrated }
        await fixture.idle()
    }

    @Test func turningMarfaOffAndOnAgainGoesOnInTheSameItem() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nfirst")
        try await offAndOn(fixture) { pad.text += "\nwhile off" }
        fixture.pause.fire()
        await fixture.idle()
        #expect(fixture.creates.count == 1)
        let update = try #require(fixture.updates(on: id).last)
        #expect(update.baseVersion == 1)
        #expect(update.body["properties"]?.object?["body"]?.string == "Trip\nfirst\nwhile off")
        #expect(!pad.isDirty)
        #expect(pad.error == nil)
    }

    @Test func turningMarfaOnAgainAfterAnotherDeviceRenamedThePadSendsItAsReadOnItsVersion() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nfirst")
        try await offAndOn(fixture) {
            _ = try await fixture.fake.copy.items.update(id, Edit(properties: ["title": .string("Renamed")], baseVersion: 1))
            try await fixture.drain()
            pad.text += "\nwhile off"
        }
        fixture.pause.fire()
        await fixture.idle()
        #expect(fixture.creates.count == 1)
        let update = try #require(fixture.updates(on: id).last)
        #expect(update.baseVersion == 1)
        #expect(update.body["properties"]?.object?["body"]?.string == "Trip\nfirst\nwhile off")
    }

    @Test func turningMarfaOnAgainAfterThePadWasDeletedElsewhereKeepsItAsANewItem() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nfirst")
        try await offAndOn(fixture) {
            _ = try await fixture.fake.copy.items.delete(id)
            try await fixture.drain()
        }
        if fixture.pause.isWaiting { fixture.pause.fire() }
        await fixture.idle()
        #expect(fixture.creates.count == 2)
        #expect(fixture.creates.last?.body["properties"]?.object?["body"]?.string == "Trip\nfirst")
        #expect(pad.marfaLink?.itemID != id)
        #expect(pad.marfaLink?.deletedElsewhere == false)
        #expect(pad.error == nil)
    }

    @Test func aPadClearedWhileMarfaWasOffStartsANewItem() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.drafts.explainedClearing = true
        let id = try await fixture.createSent("Trip\nfirst")
        try await offAndOn(fixture) {
            let start = Date(timeIntervalSince1970: 1_790_113_017)
            pad.close(now: start)
            pad.showCurrent(now: start.addingTimeInterval(901))
            try #require(pad.text.isEmpty)
        }
        pad.text = "next"
        fixture.pause.fire()
        await fixture.idle()
        #expect(fixture.creates.count == 2)
        #expect(fixture.updates(on: id).isEmpty)
    }

    @Test func movingBetweenFeedAndLibraryKeepsTheCopy() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.settings.setup = .library
        #expect(fixture.library.switching == nil)
        #expect(fixture.library.copy != nil)
        #expect(fixture.log.count("open") == 1)
    }

    @Test func marfasProblemsShowOnlyWhileThePadChoosesMarfa() async throws {
        let off = try await MarfaFixture(setup: .off, failLookup: true)
        defer { off.cleanUp() }
        #expect(off.library.problem == .signedOut)
        #expect(off.pad.error == nil)
        let feed = try await MarfaFixture(setup: .feed, failLookup: true)
        defer { feed.cleanUp() }
        #expect(feed.library.problem == .signedOut)
        #expect(feed.pad.error == PadMarfaProblem.signedOut.message)
    }

    @Test func whileTheSignInIsRefusedAPadSaysItWaitsAndANewPadSaysWhy() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let waiting = "Not sent. PadPad sends it when you sign in to Marfa again."
        pad.drafts.explainedClearing = true
        fixture.fake.verdict = { _ in .blocked(reason: .credentialRefused) }
        pad.text = "waiting for a sign-in"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let create = try #require(fixture.creates.last)
        try await fixture.drain()
        fixture.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()), connection: .keyRefused(.unauthorized(code: "unauthorized", message: "", server: nil))))
        try await waitUntil("the sign-in to be refused") { fixture.library.problem == .signedOut }
        try await fixture.heard(create.id)
        #expect(pad.error == PadMarfaProblem.signedOut.message)
        #expect(pad.draftStatus == waiting)
        // It clears as a pad the copy holds, and the next pad says why it isn't sent.
        let start = Date(timeIntervalSince1970: 1_790_113_017)
        pad.close(now: start)
        pad.showCurrent(now: start.addingTimeInterval(901))
        #expect(pad.text.isEmpty)
        #expect(pad.error == PadMarfaProblem.signedOut.message)
        pad.text = "next"
        #expect(pad.draftStatus == waiting)
    }

    @Test func aWriteWaitingForASignInIsNeverCalledKept() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.fake.verdict = { _ in .blocked(reason: .credentialRefused) }
        pad.text = "waiting for a sign-in"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let create = try #require(fixture.creates.last)
        try await fixture.drain()
        try await fixture.heard(create.id)
        // The copy hasn't said the sign-in was refused yet, but the write's answer has.
        #expect(fixture.library.problem == nil)
        #expect(pad.draftStatus == "Not sent. PadPad sends it when you sign in to Marfa again.")
    }

    @Test func turningMarfaOnWhileKeptWritesDrainCancelsTheDrain() async throws {
        let fixture = try await MarfaFixture(setup: .off, unsent: (pads: 1, writes: 2), drain: .blocksFirst)
        defer { fixture.cleanUp() }
        try await waitUntil("the kept writes to start draining") { fixture.log.all.contains("drain") }
        fixture.settings.setup = .feed
        try await waitUntil("the copy to open") { fixture.library.copy != nil }
        #expect(Array(fixture.log.all.prefix(5)) == ["unsent", "open", "drain", "drain canceled", "open"])
    }

    @Test func theOffDrainHandsItsAnswersToThePad() async throws {
        let fixture = try await MarfaFixture(setup: .off, unsent: (pads: 1, writes: 1), drain: .real,
                                             before: { fake in
            _ = try await fake.copy.items.create(Draft(type: "core.note", properties: ["body": .string("kept")],
                                                       tags: ["pad"], tier: .feed))
        })
        defer { fixture.cleanUp() }
        let write = try #require(fixture.creates.first?.id)
        try await waitUntil("the drain's answer to reach the pad") { fixture.answers.contains(write) }
        #expect(fixture.fake.writes.first { $0.id == write }?.verdict == .accepted)
    }

    @Test func aCopyStillDamagedAfterSettingItAsideSaysSo() async throws {
        let fixture = try await MarfaFixture(setup: .feed, openFailures: [MarfaSetAsideTests.damaged, MarfaSetAsideTests.damaged],
                                             hydrates: false)
        defer { fixture.cleanUp() }
        try await waitUntil("the library to give up") { fixture.library.problem == .storeDamaged }
        #expect(fixture.log.all == ["open failed", "set aside", "open failed"])
        #expect(fixture.pad.error == PadMarfaProblem.storeDamaged.message)
    }
}

// MARK: - Test doubles

/// A typing pause that waits until the test fires it.
@MainActor
final class ManualPause: PadTypingPause {
    private var waiting: (@MainActor () -> Void)?
    var isWaiting: Bool { waiting != nil }

    func restart(_ action: @escaping @MainActor () -> Void) { waiting = action }
    func cancel() { waiting = nil }

    func fire() {
        let action = waiting
        waiting = nil
        action?()
    }
}

/// A sign-in kept for one server, which a test can end or make fail.
final class ScriptedSignIns: PadSignIns {
    private struct State {
        var server: Server?
        var signOuts = 0
        var failSignOut = false
        var signOutOutcome = SignOutOutcome.endedAtServer
        var failLookup = false
        var scopes: [String]?
        var name: String?
        var browserSignIns = 0
        var codeSignIns = 0
        var codeScopes: [[String]] = []
        var leftOut: [String] = []
        var usesKey = false
    }

    private let state: Mutex<State>

    init(server: Server?) {
        state = Mutex(State(server: server))
    }

    var signOuts: Int { state.withLock { $0.signOuts } }
    /// What the next sign-outs report the server did.
    var signOutOutcome: SignOutOutcome {
        get { state.withLock { $0.signOutOutcome } }
        set { state.withLock { $0.signOutOutcome = newValue } }
    }
    var failSignOut: Bool {
        get { state.withLock { $0.failSignOut } }
        set { state.withLock { $0.failSignOut = newValue } }
    }

    var failLookup: Bool {
        get { state.withLock { $0.failLookup } }
        set { state.withLock { $0.failLookup = newValue } }
    }

    func use(_ server: Server?) { state.withLock { $0.server = server } }

    /// Whether the server stands for a key from the environment, whose scopes can't be read.
    var usesKey: Bool {
        get { state.withLock { $0.usesKey } }
        set { state.withLock { $0.usesKey = newValue } }
    }

    /// The scopes the kept sign-in reports. Nil reports none, as an older sign-in does.
    var keptScopes: [String]? {
        get { state.withLock { $0.scopes } }
        set { state.withLock { $0.scopes = newValue } }
    }

    /// The owner's name Marfa gives.
    var ownerName: String? {
        get { state.withLock { $0.name } }
        set { state.withLock { $0.name = newValue } }
    }

    var browserSignIns: Int { state.withLock { $0.browserSignIns } }
    var codeSignIns: Int { state.withLock { $0.codeSignIns } }
    /// The scopes each code sign-in asked for.
    var codeScopes: [[String]] { state.withLock { $0.codeScopes } }

    /// The scopes the next sign-ins' approvals leave out.
    var leftOut: [String] {
        get { state.withLock { $0.leftOut } }
        set { state.withLock { $0.leftOut = newValue } }
    }

    func server(at address: URL) throws -> Server? {
        try state.withLock {
            if $0.failLookup { throw CocoaError(.fileReadNoPermission) }
            return $0.server
        }
    }
    func scopes(at address: URL) throws -> [String]? { state.withLock { $0.scopes } }

    /// Keeps a sign-in for `address` that holds `scopes`, less what the approval left out, as approving the browser's
    /// page does.
    @MainActor func signInWithBrowser(to address: URL, scopes: [String]) async throws -> [String] {
        let server = try Server(url: address, key: "test-key")
        return state.withLock { state in
            state.browserSignIns += 1
            state.server = server
            state.scopes = scopes.filter { !state.leftOut.contains($0) }
            return state.leftOut
        }
    }

    func name(at address: URL) async -> String? { state.withLock { $0.server == nil ? nil : $0.name } }
    func answers(at address: URL) async -> Bool { true }

    func startCodeSignIn(to address: URL, scopes: [String]) async throws -> PadCodeSignIn {
        state.withLock {
            $0.codeSignIns += 1
            $0.codeScopes.append(scopes)
        }
        let leftOut = leftOut
        return PadCodeSignIn(code: "ABCD-EFGH", address: address, completeAddress: nil, expiresAt: .distantFuture,
                             finish: { leftOut })
    }

    func signOut(of address: URL) async throws -> SignOutOutcome {
        try state.withLock {
            if $0.failSignOut { throw URLError(.notConnectedToInternet) }
            $0.signOuts += 1
            $0.server = nil
            $0.scopes = nil
            return $0.signOutOutcome
        }
    }
}

/// What the library did to the store, in order: "unsent", "set aside", "open", "open failed", "hydrate" for a fill it
/// asked for, and "drain" for a drain of a store kept while Off.
final class EventLog: Sendable {
    private let events = Mutex<[String]>([])

    var all: [String] { events.withLock { $0 } }
    func record(_ event: String) { events.withLock { $0.append(event) } }
    func count(_ event: String) -> Int { all.filter { $0 == event }.count }
}

/// Stands in for the store's files: what it holds unsent, whether it was removed, and setting it aside.
final class ScriptedStore: Sendable {
    private struct State {
        var unsent = (pads: 0, writes: 0)
        var removed = false
        var setAside = true
        var queue: (@Sendable () async throws -> [QueuedWrite])?
    }

    private let state = Mutex(State())
    let log: EventLog

    init(log: EventLog) {
        self.log = log
    }

    var setAside: Bool {
        get { state.withLock { $0.setAside } }
        set { state.withLock { $0.setAside = newValue } }
    }

    var unsent: (pads: Int, writes: Int) {
        get { state.withLock { $0.unsent } }
        set { state.withLock { $0.unsent = newValue } }
    }

    var removed: Bool { state.withLock { $0.removed } }

    /// Reads the unsent writes from this queue, as a closed store's would read, instead of `unsent`.
    var queue: (@Sendable () async throws -> [QueuedWrite])? {
        get { state.withLock { $0.queue } }
        set { state.withLock { $0.queue = newValue } }
    }

    /// The writes a closed store would list: those the server hasn't taken.
    static func unsent(_ queue: [QueuedWrite]) -> [UnsentWrite] {
        queue.compactMap { write in
            let verdict: String?
            switch write.verdict {
            case nil: verdict = nil
            case .blocked?: verdict = "blocked"
            case .refused?: verdict = "refused"
            case .dead?: verdict = "dead"
            default: return nil
            }
            return UnsentWrite(id: write.id, kind: "\(write.kind)", itemId: write.itemId, body: "", verdict: verdict)
        }
    }

    var files: PadMarfaLibrary.StoreFiles {
        PadMarfaLibrary.StoreFiles(
            unsent: { [self] _, settled in
                log.record("unsent")
                var unsent = self.unsent
                if let queue = self.queue {
                    let losing = PadMarfaLibrary.Unsent.losing(Self.unsent(try await queue()), settled: settled)
                    unsent = (PadMarfaLibrary.Unsent.pads(losing), losing.count)
                }
                return PadMarfaLibrary.Unsent(pads: unsent.pads, writes: unsent.writes,
                                              remove: { self.state.withLock { $0.removed = true } })
            },
            setAside: { [self] _ in
                log.record("set aside")
                return setAside
            })
    }
}

/// Runs a test's step around the library's reads of one item, so a test can interleave an answer with a read.
@MainActor
final class ScriptedReads {
    /// Runs before the read starts.
    var before: (@MainActor (_ id: String) async throws -> Void)?
    /// Runs after the copy answered, before the reader returns the row.
    var after: (@MainActor (_ id: String) async throws -> Void)?
    /// Items the copy answers as not held, as before it read a copy the server made.
    var hidden: Set<String> = []
    /// Runs after the library read the copy's queue, before it acts on what it read.
    var queueAfter: (@MainActor () async throws -> Void)?
    /// Changes each write the queue read shows, as the core would and the fake can't.
    var queueShows: (@MainActor (QueuedWrite) -> QueuedWrite)?
    /// Runs before a pad's write is queued. Throwing stops the write.
    var writeBefore: (@MainActor (PadMarfaWrite) async throws -> Void)?
    /// Runs after a pad's write is queued, before the pad learns of it.
    var writeAfter: (@MainActor (QueuedWrite) async throws -> Void)?

    func read(_ id: String, in copy: WorkingCopy) async throws -> Item? {
        try await before?(id)
        let row = hidden.contains(id) ? nil : try await copy.items.get(id)
        try await after?(id)
        return row
    }

    func readQueue(of copy: WorkingCopy) async throws -> [QueuedWrite] {
        var writes = try await copy.queue.all()
        try await queueAfter?()
        if let queueShows { writes = writes.map(queueShows) }
        return writes
    }

    func queue(_ write: PadMarfaWrite, in copy: WorkingCopy) async throws -> QueuedWrite {
        try await writeBefore?(write)
        let queued: QueuedWrite
        switch write {
        case .create(let draft): queued = try await copy.items.create(draft)
        case .update(let id, let edit): queued = try await copy.items.update(id, edit)
        case .updateAsRead(let id, let edit): queued = try await copy.items.updateAsRead(id, edit)
        case .trash(let id): queued = try await copy.items.delete(id)
        case .restore(let id): queued = try await copy.items.restore(id)
        }
        try await writeAfter?(queued)
        return queued
    }
}

/// Holds the library's settling of a drain the driver ran, so a test acts while the drain runs.
final class DrainGate: Sendable {
    private struct State {
        var armed = false
        var entered = false
        var waiting: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())

    /// Whether a drain reached the gate since it was armed.
    var entered: Bool { state.withLock { $0.entered } }

    /// Makes the next drain wait at the gate until `open()`.
    func arm() {
        state.withLock {
            $0.armed = true
            $0.entered = false
        }
    }

    func open() {
        let waiting = state.withLock { state in
            state.armed = false
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume()
    }

    func pass() async {
        await withCheckedContinuation { (waiting: CheckedContinuation<Void, Never>) in
            let holds = state.withLock { state in
                guard state.armed else { return false }
                state.entered = true
                state.waiting = waiting
                return true
            }
            if !holds { waiting.resume() }
        }
    }
}

/// How the fixture's library drains a store kept while Off.
enum FixtureDrain {
    /// Records the drain and sends nothing; a test drains the fake itself.
    case logged
    /// Records the drain and drains the copy it was given.
    case real
    /// Records the drain, and the first one waits until it is canceled.
    case blocksFirst
}

/// Holds answers on their way to the pad, as if the copy's changes told them late.
@MainActor
final class AnswerGate {
    var holding = false
    private(set) var held: [PadMarfaAnswer] = []

    func hold(_ answers: [PadMarfaAnswer]) { held += answers }

    func release() -> [PadMarfaAnswer] {
        holding = false
        defer { held = [] }
        return held
    }
}

/// The Files settings a test starts from: Save to This Mac (`off`), or Marfa with drafts kept in the feed, in the
/// library, or on this Mac until they clear.
enum MarfaSetup: CaseIterable {
    case off, feed, library, untilCleared

    var tier: Tier? {
        switch self {
        case .feed: .feed
        case .library: .library
        case .off, .untilCleared: nil
        }
    }
}

extension PadMarfaSettings {
    var setup: MarfaSetup {
        get {
            guard isOn else { return .off }
            return switch drafts {
            case .feed: .feed
            case .library: .library
            case .untilCleared: .untilCleared
            }
        }
        set {
            switch newValue {
            case .off: saveTo = .thisMac
            case .feed: drafts = .feed; saveTo = .marfa
            case .library: drafts = .library; saveTo = .marfa
            case .untilCleared: drafts = .untilCleared; saveTo = .marfa
            }
        }
    }

    func setProperties(json: String) throws {
        setProperties(try JSONObject(json: json))
    }
}

/// A workspace whose quick pad keeps its drafts in a fake working copy. Nothing reaches a server or the keychain.
@MainActor
struct MarfaFixture {
    static let noteType = ItemType(
        id: "core.note",
        fields: [
            TypeField(name: "title", type: "string", declaredBy: "core.note"),
            TypeField(name: "body", type: "string", required: true, declaredBy: "core.note"),
            TypeField(name: "project", type: "string", declaredBy: "core.note"),
        ],
        titleField: "title", bodyField: "body")
    /// A type with no body field, which a note is never saved as.
    static let taskType = ItemType(
        id: "core.task", fields: [TypeField(name: "title", type: "string", declaredBy: "core.task")], titleField: "title")

    let fake: FakeCopy
    let library: PadMarfaLibrary
    let workspace: PadWorkspace
    let settings: PadMarfaSettings
    let signIns: ScriptedSignIns
    let log = EventLog()
    let store: ScriptedStore
    let reads = ScriptedReads()
    let bin = ScriptedBin()
    let answers = AnswerLog()
    let gate = AnswerGate()
    let pause = ManualPause()
    let alerts = AlertRecorder()
    let drainGate = DrainGate()
    let defaults: UserDefaults
    private let suite: String
    /// The folder the fixture's drafts and files are saved in.
    let root: URL

    var pad: PadDocument { workspace.quickPad }

    /// `unsent` is what the store holds before the library starts, `openFailures` what the first opens throw and
    /// `fillFailures` what the first fills the library asks for throw.
    /// `before` runs on the fake before the library starts. Unless `hydrates` is false, it waits for the copy to hydrate
    /// when Marfa is on.
    ///
    /// The copy's driver is held, so nothing reaches the fake's server until a test drains it, unless `sends`, when the
    /// driver drains as it would in the app.
    ///
    /// `relaunching` starts PadPad again over an earlier fixture's copy and settings, as after quitting: a new
    /// workspace and library, the same queue, defaults and recovered drafts. The earlier library hears nothing more.
    ///
    /// With `reopens`, closing the copy leaves the fake open, so turning Marfa off and on again opens it again, and
    /// the store's unsent writes are read from its queue.
    ///
    /// Without `readsQueue`, the library's reads of the queue fail until a test clears `reads.queueAfter`, so a look
    /// through the queue withdraws nothing, as while the server can't be reached.
    init(setup destination: MarfaSetup, type: String = PadMarfaSettings.defaultType, signedIn: Bool = true,
         failLookup: Bool = false, unsent: (pads: Int, writes: Int) = (0, 0), openFailures: [any Error] = [],
         fillFailures: [any Error] = [],
         setAside: Bool = true, drain: FixtureDrain = .logged, reopens: Bool = false, sends: Bool = false,
         readsQueue: Bool = true,
         relaunching previous: MarfaFixture? = nil,
         before: (@MainActor (FakeCopy) async throws -> Void)? = nil, hydrates: Bool = true) async throws {
        let fake: FakeCopy
        if let previous {
            suite = previous.suite
            defaults = previous.defaults
            root = previous.root
            fake = previous.fake
            // The earlier launch's driver sends nothing more.
            await previous.library.driver?.hold()
            previous.silence()
            settings = PadMarfaSettings(defaults: defaults)
            settings.setup = destination
        } else {
            suite = "pad-marfa-tests-\(UUID().uuidString)"
            defaults = try #require(UserDefaults.tracked(suiteName: suite))
            defaults.setLifecyclePreferences(saveAutomatically: false)
            root = FileManager.default.temporaryDirectory.appending(path: suite)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            fake = WorkingCopy.fake(itemTypes: [Self.noteType, Self.taskType])
            settings = PadMarfaSettings(defaults: defaults)
            settings.server = "https://marfa.example.com"
            settings.setup = destination
            settings.setType(type)
        }
        self.fake = fake
        signIns = ScriptedSignIns(server: signedIn ? try Server(url: URL(string: settings.server)!, key: "test-key") : nil)
        signIns.failLookup = failLookup
        let log = log
        store = ScriptedStore(log: log)
        store.unsent = unsent
        store.setAside = setAside
        let reads = reads
        if reopens {
            store.queue = { try await fake.copy.queue.all() }
        }
        let failures = Mutex(openFailures)
        let fillFailures = Mutex(fillFailures)
        let blocked = Mutex(drain == .blocksFirst)
        let drainGate = drainGate
        library = PadMarfaLibrary(settings: settings, signIns: signIns, store: root.appending(path: "copy.sqlite"),
                                  files: store.files,
                                  opener: { _, _ in
                                      if let failure = failures.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                                          log.record("open failed")
                                          throw failure
                                      }
                                      log.record("open")
                                      return fake.copy
                                  },
                                  filler: { _, _ in
                                      log.record("hydrate")
                                      if let failure = fillFailures.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                                          throw failure
                                      }
                                      return true
                                  },
                                  drainer: { copy in
                                      log.record("drain")
                                      switch drain {
                                      case .logged:
                                          return nil
                                      case .real:
                                          return try? await copy.queue.drain()
                                      case .blocksFirst:
                                          guard blocked.withLock({ first in defer { first = false }; return first }) else { return nil }
                                          let (waiting, held) = AsyncStream<Void>.makeStream()
                                          for await _ in waiting {}
                                          held.finish()
                                          log.record("drain canceled")
                                          return nil
                                      }
                                  },
                                  driverStart: { driver in if !sends { await driver.hold() } },
                                  beforeSettling: { await drainGate.pass() },
                                  reader: { copy, id in try await reads.read(id, in: copy) },
                                  closer: { copy, driver in
                                      if reopens {
                                          await driver?.hold()
                                      } else if let driver {
                                          await driver.close()
                                      } else {
                                          await copy.close()
                                      }
                                  },
                                  queueReader: { copy in try await reads.readQueue(of: copy) },
                                  writer: { copy, write in try await reads.queue(write, in: copy) },
                                  binReader: { [bin] _, _, cursor in try await bin.page(after: cursor) })
        let saved = root.appending(path: "Saved", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
        workspace = PadWorkspace(settings: AppSettings(defaults: defaults), defaults: defaults, presentsWindows: false,
                                 defaultFolder: root, presentAlert: alerts.present, marfa: library,
                                 recoveredDrafts: PadRecoveredDrafts(folder: root.appending(path: "Recovered Drafts")),
                                 copyPath: { _ in }, selectSaveFile: { _, name in Self.unused(name, in: saved) })
        let answers = answers
        let gate = gate
        let deliver = library.onAnswers
        library.onAnswers = { heard in
            guard !gate.holding else {
                gate.hold(heard)
                return []
            }
            answers.record(heard)
            return deliver?(heard) ?? []
        }
        pad.marfaPause = pause
        if !readsQueue { reads.queueAfter = { throw MarfaError.network(message: "offline") } }
        try await before?(fake)
        workspace.restoreRecoveredDrafts()
        library.start()
        guard signedIn, !failLookup, destination != .off, hydrates else { return }
        _ = await library.workingCopy()
        try await waitUntil("the copy to hydrate") { [library] in library.hasHydrated }
        pause.cancel()
    }

    /// `name` in `folder`, numbered when a file has it, as a save panel would never replace a file unasked.
    static func unused(_ name: String, in folder: URL) -> URL {
        var url = folder.appending(path: name)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(path: "\(number) \(name)")
            number += 1
        }
        return url
    }

    /// Stops the library and workspace hearing anything, as if PadPad quit. The copy stays open for the next launch.
    func silence() {
        library.onChange = nil
        library.onAnswers = nil
        library.onProblem = nil
        library.onOpen = nil
        library.onHydrate = nil
        library.onLocalDraft = nil
        library.onFailure = nil
    }

    /// The drafts PadPad opened with text Marfa didn't take.
    var recovered: [PadDocument] { workspace.documents.filter { $0.url == nil && $0.marfa == nil } }

    var creates: [QueuedWrite] { fake.writes.filter { $0.kind == .createItem } }

    /// The updates queued on `id`.
    func updates(on id: String) -> [QueuedWrite] {
        fake.writes.filter { $0.kind == .updateItem && $0.itemId == id }
    }

    /// An item of PadPad's that the server took, as the copy a conflict makes would be.
    func serverItem(_ body: String) async throws -> String {
        let write = try await fake.copy.items.create(Draft(type: "core.note", properties: ["body": .string(body)],
                                                           tier: .feed))
        try await drain()
        return try #require(write.itemId)
    }

    /// The quick pad's item as the copy holds it.
    func item() async throws -> Item? {
        guard let id = pad.marfaLink?.itemID else { return nil }
        return try await fake.copy.items.get(id)
    }

    func drain() async throws {
        _ = try await fake.copy.queue.drain()
    }

    /// Sends the queue through the copy's driver, as PadPad does, so a write blocked on a spent key is released once.
    /// The driver is held again afterwards.
    func send() async throws {
        let driver = try #require(library.driver)
        driver.resume()
        _ = await driver.sendNow()
        await driver.hold()
    }

    /// Lets the pad hear the answers the gate held, and forgets those the pad handled.
    func releaseAnswers() async throws {
        let held = gate.release()
        guard !held.isEmpty, let deliver = library.onAnswers else { return }
        let forget = deliver(held)
        if !forget.isEmpty { _ = try await fake.copy.queue.forgetAnswered(ids: forget) }
    }

    /// Waits until every step the pad queued for Marfa has finished, including steps those steps queued.
    func idle() async {
        while true {
            let sending = pad.marfaSending
            _ = await sending?.value
            if pad.marfaSending == sending { return }
        }
    }

    /// Waits until the pad heard the answer to `write`, then until what it did about it finished.
    func heard(_ write: String) async throws {
        try await waitUntil("the pad to hear the answer to \(write)") { answers.contains(write) }
        await idle()
    }

    /// Types `text`, lets the pause send it, and lets the server take it, so the item is at version 1.
    func createSent(_ text: String) async throws -> String {
        pad.text = text
        pause.fire()
        _ = await pad.marfaSending?.value
        try await drain()
        let create = try #require(creates.last)
        if !gate.holding { try await heard(create.id) }
        return try #require(pad.marfaLink?.itemID)
    }

    /// Changes the item as another device would: the server takes the change and the copy holds its answer.
    /// Another device's edit. The fake keeps it in PadPad's own queue, so one that changes only fields a conflicted edit
    /// of PadPad's copied would continue onto the copy, which the fake can't model; a `title` keeps it apart.
    func editElsewhere(_ id: String, body: String, title: String? = nil) async throws {
        let held = try #require(try await fake.copy.items.get(id))
        var edit = Edit(properties: ["body": .string(body)], baseVersion: held.version)
        if let title { edit.properties["title"] = .string(title) }
        let write = try await fake.copy.items.update(id, edit)
        try await drain()
        guard !gate.holding, fake.writes.contains(where: { $0.id == write.id && $0.verdict != nil }) else { return }
        try await heard(write.id)
    }

    /// Queues a note on each of `pads` items that the server hasn't taken, with a second write on the first.
    func queueUnsent(pads: Int) async throws {
        var first: String?
        for pad in 0..<pads {
            let write = try await fake.copy.items.create(Draft(type: "core.note",
                                                               properties: ["body": .string("unsent \(pad)")]))
            first = first ?? write.itemId
        }
        if let first {
            _ = try await fake.copy.items.update(first, Edit(properties: ["body": "unsent again"], baseVersion: 0))
        }
    }

    /// The writes the copy's queue still holds.
    func queued() async throws -> [QueuedWrite] {
        try await fake.copy.queue.all()
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        defaults.discardDomain(suite)
    }
}

/// Stands in for the server's Trash, which the fake copy doesn't answer: the pages it serves, or the error it throws.
@MainActor
final class ScriptedBin {
    var pages: [BinPage] = []
    var error: (any Error)?

    func page(after cursor: String?) async throws -> BinPage {
        if let error { throw error }
        let index = cursor.flatMap(Int.init) ?? 0
        guard index < pages.count else { return BinPage(items: [], nextCursor: nil) }
        return pages[index]
    }
}

/// The answers the pad was told about, in order.
@MainActor
final class AnswerLog {
    private(set) var all: [PadMarfaAnswer] = []

    func record(_ answers: [PadMarfaAnswer]) { all += answers }
    func contains(_ write: String) -> Bool { all.contains { $0.id == write } }
}


/// Moving notes to the Trash from All Notes and History, and restoring them from Settings.
@MainActor
@Suite struct MarfaTrashTests {
    nonisolated static let refused = Verdict.refused(Refusal(reason: "refused", code: "forbidden", message: "Not allowed."))

    /// A note made elsewhere and taken by the server.
    private func note(_ body: String, title: String = "Elsewhere", in fixture: MarfaFixture) async throws -> String {
        let made = try await fixture.fake.copy.items.create(Draft(type: "core.note",
                                                                    properties: ["title": .string(title), "body": .string(body)],
                                                                    tier: .library))
        try await fixture.drain()
        return try #require(made.itemId)
    }

    private func window(on id: String, in fixture: MarfaFixture) async throws -> PadDocument {
        await fixture.workspace.openNote(id)
        return try #require(fixture.workspace.documents.first { $0.marfaNoteID == id })
    }

    @Test func movingANoteToTheTrashQueuesADeleteAndTheTrashListsIt() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("to throw away", in: fixture)
        #expect(await fixture.workspace.moveToTrash(id, name: "Elsewhere"))
        let delete = try #require(fixture.fake.writes.last)
        #expect(delete.kind == .deleteItem)
        #expect(delete.itemId == id)
        #expect(try await fixture.library.notes().contains { $0.id == id } == false)
        // Still on its way, so only the copy shows it in the Trash.
        let trashed = try await fixture.library.trashedNotes()
        #expect(trashed.map(\.id) == [id])
        #expect(trashed.first?.name == "Elsewhere")
    }

    @Test func theTrashListsMarfasBinOnceAndLeavesOutANoteBeingRestored() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("kept in the bin", in: fixture)
        _ = try await fixture.fake.copy.items.delete(id)
        try await fixture.drain()
        let row = try #require(try await fixture.fake.copy.items.list(ListFilters(types: ["core.note"], states: [.trashed])).rows.first)
        var other = row
        other.id = "elsewhere-binned"
        other.title = "From the bin"
        var task = row
        task.id = "a-task"
        task.type = "core.task"
        fixture.bin.pages = [BinPage(items: [row, other], nextCursor: "1"), BinPage(items: [task], nextCursor: nil)]
        let listed = try await fixture.library.trashedNotes()
        #expect(Set(listed.map(\.id)) == [id, "elsewhere-binned"])
        #expect(listed.count == 2)

        fixture.fake.verdict = { _ in nil }
        try await fixture.library.restore(try #require(listed.first { $0.id == id }))
        #expect(fixture.fake.writes.last?.kind == .restoreItem)
        #expect(try await fixture.library.trashedNotes().map(\.id) == ["elsewhere-binned"])
    }

    @Test func restoringPutsTheNoteBack() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("comes back", in: fixture)
        #expect(await fixture.workspace.moveToTrash(id, name: "Elsewhere"))
        let trashed = try #require(try await fixture.library.trashedNotes().first)
        try await fixture.library.restore(trashed)
        try await fixture.drain()
        #expect(try await fixture.library.notes().contains { $0.id == id && $0.body == "comes back" })
        #expect(try await fixture.library.trashedNotes().isEmpty)
    }

    @Test func theTrashSaysWhenItCantBeReached() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.bin.error = MarfaError.network(message: "offline")
        await #expect(throws: PadTrashProblem.offline) { try await fixture.library.trashedNotes() }
        #expect(PadTrashProblem.offline.localizedDescription
            == "PadPad can’t reach the Trash right now. Try again when you’re online.")
        fixture.bin.error = MarfaError.unauthorized(code: "unauthorized", message: "revoked", server: nil)
        await #expect(throws: PadTrashProblem.signedOut) { try await fixture.library.trashedNotes() }
        #expect(PadTrashProblem.signedOut.localizedDescription == "Sign in again to see the Trash.")
    }

    @Test func theTrashAsksForASignInWhileSignedOut() async throws {
        let fixture = try await MarfaFixture(setup: .feed, signedIn: false)
        defer { fixture.cleanUp() }
        await #expect(throws: PadTrashProblem.signedOut) { try await fixture.library.trashedNotes() }
    }

    @Test func theConfirmationNamesTheNote() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("asks first", title: "Groceries", in: fixture)
        fixture.workspace.confirmMoveToTrash(id, name: "Groceries", in: nil)
        try await waitUntil("the confirmation") { fixture.alerts.last != nil }
        #expect(fixture.alerts.last == PadAlert(title: "Move “Groceries” to Trash?",
                                                message: "You can restore it from the Trash.", action: .moveToTrash))
        // Cancel moves nothing.
        await settleRunLoop()
        #expect(!fixture.fake.writes.contains { $0.kind == .deleteItem })
    }

    @Test func aWindowShowingOnlyWhatMarfaHoldsCloses() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("all saved", in: fixture)
        let window = try await window(on: id, in: fixture)
        #expect(window.leavesForTrashCleanly)
        fixture.alerts.confirms = true
        fixture.workspace.confirmMoveToTrash(id, name: "Elsewhere", in: nil)
        try await waitUntil("the move") { fixture.fake.writes.contains { $0.kind == .deleteItem } }
        #expect(fixture.alerts.last?.message == "You can restore it from the Trash.")
        try await waitUntil("the window to close") { !fixture.workspace.documents.contains { $0 === window } }
        #expect(fixture.workspace.pad(showing: id) == nil)
    }

    /// Text typed in a note window and not sent yet stays there, unsaved, and Save keeps it as a new note. The note in
    /// the Trash keeps what Marfa held.
    @Test func aWindowWithUnsentTextKeepsItAndSaveMakesANewNote() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("before", in: fixture)
        let window = try await window(on: id, in: fixture)
        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "typed, not sent"
        #expect(!window.leavesForTrashCleanly)
        fixture.alerts.confirms = true
        fixture.workspace.confirmMoveToTrash(id, name: "Elsewhere", in: nil)
        try await waitUntil("the move") { fixture.fake.writes.contains { $0.kind == .deleteItem } }
        #expect(fixture.alerts.last?.message == "You can restore it from the Trash. Its window stays open with your "
            + "unsaved changes. To keep them as a new note, save them.")
        #expect(fixture.workspace.documents.contains { $0 === window })
        #expect(window.text == "typed, not sent")
        #expect(window.isDirty)
        #expect(window.error == PadDocument.movedToTrash)
        #expect(!pause.isWaiting)
        #expect(!window.marfaHoldsText())
        #expect(fixture.updates(on: id).isEmpty, "nothing was sent to the note after it moved")

        // Marfa telling of the delete changes nothing the window shows.
        try await fixture.drain()
        await window.reconcileWithMarfa()?.value
        #expect(window.error == PadDocument.movedToTrash)
        #expect(window.text == "typed, not sent")

        await window.saveToMarfa()
        try await fixture.drain()
        let newID = try #require(window.marfaLink?.itemID)
        #expect(newID != id)
        let saved = try #require(try await fixture.fake.copy.items.get(newID))
        #expect(saved.body == "typed, not sent")
        #expect(saved.title == "Elsewhere")
        #expect(window.notice == "Saved to Marfa")
        #expect(fixture.updates(on: id).isEmpty)
    }

    /// A send already on its way goes before the move, and the window still keeps what it shows.
    @Test func aSendOnItsWayGoesBeforeTheMove() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("before", in: fixture)
        let window = try await window(on: id, in: fixture)
        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "on its way"
        pause.fire()
        #expect(await fixture.workspace.moveToTrash(id, name: "Elsewhere"))
        let kinds = fixture.fake.writes.filter { $0.itemId == id }.map(\.kind)
        #expect(kinds.suffix(2) == [.updateItem, .deleteItem])
        #expect(window.text == "on its way")
        #expect(window.error == PadDocument.movedToTrash)
    }

    @Test func theQuickPadShowingOnlyWhatMarfaHoldsStartsANewDraft() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await fixture.createSent("quick note")
        #expect(fixture.pad.leavesForTrashCleanly)
        #expect(await fixture.workspace.moveToTrash(id, name: "quick note"))
        #expect(fixture.pad.text.isEmpty)
        #expect(fixture.pad.marfaLink == nil)
        #expect(fixture.fake.writes.last?.kind == .deleteItem)
    }

    @Test func theQuickPadWithUnsentTextKeepsIt() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await fixture.createSent("quick note")
        fixture.pad.text = "quick note, more"
        fixture.alerts.confirms = true
        fixture.workspace.confirmMoveToTrash(id, name: "quick note", in: nil)
        try await waitUntil("the move") { fixture.fake.writes.contains { $0.kind == .deleteItem } }
        #expect(fixture.alerts.last?.message == "You can restore it from the Trash. The quick pad keeps your unsaved "
            + "changes. To keep them as a new note, save them.")
        #expect(fixture.pad.text == "quick note, more")
        #expect(fixture.pad.isDirty)
        #expect(fixture.pad.error == PadDocument.movedToTrash)
        #expect(fixture.pad.clearIfExpired(now: .now.addingTimeInterval(3600)) == nil)
        #expect(fixture.pad.text == "quick note, more", "the pad doesn't clear text Marfa doesn't hold")
    }

    /// A move Marfa refused is told once, with the note's name, and let go of, so the note is back and nothing loops.
    @Test func aRefusedMoveIsToldOnceAndLetGo() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("stays", title: "Keep me", in: fixture)
        fixture.fake.verdict = { $0.kind == .deleteItem ? Self.refused : .accepted }
        #expect(await fixture.workspace.moveToTrash(id, name: "Keep me"))
        let delete = try #require(fixture.fake.writes.last)
        try await fixture.drain()
        fixture.library.recoverSoon()
        try await waitUntil("the refusal to be told") { fixture.alerts.alerts.contains { $0.title.contains("Trash") } }
        await fixture.library.recoveriesFinished()
        #expect(fixture.alerts.last?.title == "“Keep me” wasn’t moved to the Trash")
        #expect(fixture.alerts.last?.message == "Marfa refused it: Not allowed. It’s still in All Notes.")
        #expect(try await fixture.queued().contains { $0.id == delete.id } == false)
        fixture.library.recoverSoon()
        await fixture.library.recoveriesFinished()
        #expect(fixture.alerts.alerts.filter { $0.title.contains("Trash") }.count == 1)
        #expect(fixture.recovered.isEmpty, "a move carries no text to show")
        #expect(try await fixture.library.notes().contains { $0.id == id })
    }

    /// A move of a note already in the Trash, or gone, did what it was for, so it goes without a word. Marfa answers
    /// both `404 item_not_found`, with `trashed` for a note in the Trash.
    @Test(arguments: [Refusal(reason: "item_not_found", code: "item_not_found"),
                      Refusal(reason: "item_not_found", code: "item_not_found", trashed: true)])
    func aMoveOfANoteAlreadyGoneGoesQuietly(refusal: Refusal) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("gone", in: fixture)
        fixture.fake.verdict = { write in write.kind == .deleteItem ? .refused(refusal) : .accepted }
        #expect(await fixture.workspace.moveToTrash(id, name: "Elsewhere"))
        try await fixture.drain()
        fixture.library.recoverSoon()
        await fixture.library.recoveriesFinished()
        #expect(fixture.alerts.alerts.isEmpty)
        #expect(try await fixture.queued().contains { $0.kind == .deleteItem } == false)
    }

    @Test func aRefusedRestoreIsToldOnce() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("binned", title: "Old", in: fixture)
        #expect(await fixture.workspace.moveToTrash(id, name: "Old"))
        try await fixture.drain()
        fixture.fake.verdict = { $0.kind == .restoreItem ? Self.refused : .accepted }
        try await fixture.library.restore(PadTrashedNote(id: id, name: "Old", trashedAt: nil))
        try await fixture.drain()
        fixture.library.recoverSoon()
        try await waitUntil("the refusal to be told") { !fixture.alerts.alerts.isEmpty }
        await fixture.library.recoveriesFinished()
        #expect(fixture.alerts.alerts == [PadAlert(title: "“Old” wasn’t restored", message: "Marfa refused it: Not allowed.")])
        #expect(try await fixture.queued().contains { $0.kind == .restoreItem } == false)
    }

    /// Marfa answers `400 invalid_transition` to a restore of a note no longer in the Trash, and `404 item_not_found`
    /// to one of a note deleted for good. The alert says which.
    @Test(arguments: [
        (Refusal(reason: "invalid_transition", code: "invalid_transition", message: "Item is not in the trash."),
         PadAlert(title: "“Old” was already restored", message: "It’s no longer in the Trash.")),
        (Refusal(reason: "item_not_found", code: "item_not_found", message: "Item not found."),
         PadAlert(title: "“Old” wasn’t restored", message: "It’s no longer in Marfa.")),
    ])
    func aRestoreSaysWhereTheNoteIs(refusal: Refusal, alert: PadAlert) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("binned", title: "Old", in: fixture)
        #expect(await fixture.workspace.moveToTrash(id, name: "Old"))
        try await fixture.drain()
        fixture.fake.verdict = { $0.kind == .restoreItem ? .refused(refusal) : .accepted }
        try await fixture.library.restore(PadTrashedNote(id: id, name: "Old", trashedAt: nil))
        try await fixture.drain()
        fixture.library.recoverSoon()
        try await waitUntil("the refusal to be told") { !fixture.alerts.alerts.isEmpty }
        await fixture.library.recoveriesFinished()
        #expect(fixture.alerts.alerts == [alert])
    }

    /// A window that kept its text through a move Marfa refused goes on in its note: it no longer says the note is in
    /// the Trash, opening the note brings it forward, and its text goes to the note, never to a new one.
    @Test func aWindowGoesOnInItsNoteWhenTheMoveIsRefused() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("before", in: fixture)
        let window = try await window(on: id, in: fixture)
        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "typed, not sent"
        fixture.fake.verdict = { $0.kind == .deleteItem ? Self.refused : .accepted }
        #expect(await fixture.workspace.moveToTrash(id, name: "Elsewhere"))
        #expect(window.error == PadDocument.movedToTrash)
        try await fixture.drain()
        fixture.library.recoverSoon()
        try await waitUntil("the refusal to be told") { fixture.alerts.alerts.contains { $0.title.contains("Trash") } }
        await fixture.library.recoveriesFinished()
        try await waitUntil("the window to go on in its note") { window.marfaLink?.deletedElsewhere == false }
        _ = await window.marfaSending?.value
        #expect(window.error == nil)
        #expect(window.marfaLink?.trashedHere == false)
        #expect(window.text == "typed, not sent")
        #expect(window.marfaLink?.itemID == id)
        #expect(fixture.workspace.pad(showing: id) === window)

        let creates = fixture.creates.count
        await window.saveToMarfa()
        try await fixture.drain()
        #expect(window.marfaLink?.itemID == id)
        #expect(window.notice == "Saved to Marfa")
        #expect(fixture.creates.count == creates, "Save updated the note instead of making a new one")
        #expect(try await fixture.fake.copy.items.get(id)?.body == "typed, not sent")
    }

    /// A window that kept its text through a move goes on in its note once the note is restored, and sends its text to
    /// it.
    @Test func aWindowGoesOnInItsNoteWhenTheNoteIsRestored() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("before", in: fixture)
        let window = try await window(on: id, in: fixture)
        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "typed, not sent"
        #expect(await fixture.workspace.moveToTrash(id, name: "Elsewhere"))
        try await fixture.drain()
        await window.reconcileWithMarfa()?.value
        #expect(window.error == PadDocument.movedToTrash)

        let creates = fixture.creates.count
        try await fixture.library.restore(PadTrashedNote(id: id, name: "Elsewhere", trashedAt: nil))
        try await waitUntil("the window to go on in its note") { window.marfaLink?.deletedElsewhere == false }
        #expect(window.error == nil)
        #expect(window.text == "typed, not sent")
        #expect(fixture.workspace.pad(showing: id) === window)
        #expect(pause.isWaiting, "the window sends its text to the note after the pause")
        pause.fire()
        _ = await window.marfaSending?.value
        try await fixture.drain()
        #expect(fixture.creates.count == creates)
        #expect(try await fixture.fake.copy.items.get(id)?.body == "typed, not sent")
        #expect(!window.isDirty)
    }

    /// A send that finishes while the confirmation is open doesn't make it false: the window it said stays open does.
    @Test func theConfirmationHoldsWhenASendFinishesWhileItIsOpen() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("before", in: fixture)
        let window = try await window(on: id, in: fixture)
        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "typed, not sent"
        fixture.alerts.confirms = true
        fixture.alerts.waits = true
        fixture.workspace.confirmMoveToTrash(id, name: "Elsewhere", in: nil)
        try await waitUntil("the confirmation") { fixture.alerts.last != nil }
        #expect(fixture.alerts.last?.message == "You can restore it from the Trash. Its window stays open with your "
            + "unsaved changes. To keep them as a new note, save them.")
        pause.fire()
        _ = await window.marfaSending?.value
        try await fixture.drain()
        #expect(window.leavesForTrashCleanly)
        fixture.alerts.answer()
        try await waitUntil("the move") { fixture.fake.writes.contains { $0.kind == .deleteItem } }
        await settleRunLoop()
        #expect(fixture.workspace.documents.contains { $0 === window })
        #expect(window.text == "typed, not sent")
        #expect(window.error == PadDocument.movedToTrash)
    }

    /// Signing out removes a move Marfa hadn't taken, so a window that kept its text no longer says the note moved.
    @Test func signingOutTakesBackTheTrashMessage() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("before", in: fixture)
        let window = try await window(on: id, in: fixture)
        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "typed, not sent"
        #expect(await fixture.workspace.moveToTrash(id, name: "Elsewhere"))
        #expect(window.error == PadDocument.movedToTrash)
        #expect(await fixture.library.signOut { _ in true } == .signedOut)
        #expect(window.error == nil)
        #expect(window.text == "typed, not sent")
        #expect(window.isDirty)
    }

    /// A send queued while a move waits for a send on its way goes after the move, so it neither reaches the note nor
    /// marks the window saved.
    @Test func aSendQueuedDuringTheMoveDoesntMarkTheWindowSaved() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await note("before", in: fixture)
        let window = try await window(on: id, in: fixture)
        let pause = ManualPause()
        window.marfaPause = pause
        window.text = "on its way"
        pause.fire()
        let moving = Task { await fixture.workspace.moveToTrash(id, name: "Elsewhere") }
        await Task.yield()
        window.text = "typed after"
        window.queueMarfaSend()
        #expect(await moving.value)
        _ = await window.marfaSending?.value
        #expect(window.error == PadDocument.movedToTrash)
        #expect(window.isDirty)
        let kinds = fixture.fake.writes.filter { $0.itemId == id }.map(\.kind)
        #expect(kinds.last == .deleteItem, "nothing went to the note after the move")
    }

    @Test func historyOffersTheTrashForNotesOnly() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await fixture.createSent("in history")
        fixture.library.refreshRecentNotes()
        try await waitUntil("History to list the note") {
            fixture.workspace.historyItems(for: fixture.pad).contains { $0.id == "marfa:" + id }
        }
        let item = try #require(fixture.workspace.historyItems(for: fixture.pad).first { $0.id == "marfa:" + id })
        #expect(item.trash != nil)
        item.trash?()
        try await waitUntil("the confirmation") { fixture.alerts.last?.action == .moveToTrash }
    }
}
