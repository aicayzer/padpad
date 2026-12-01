import AppKit
import Foundation
import Marfa
import MarfaTesting
import Synchronization
import Testing
@testable import Pad

@MainActor
@Suite struct MarfaDraftTests {
    @Test(arguments: [PadMarfaDestination.feed, .library])
    func firstTextCreatesAnItemInTheDestinationsTier(_ destination: PadMarfaDestination) async throws {
        let fixture = try await MarfaFixture(destination: destination)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "# Groceries\n\nmilk"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let item = try #require(try await fixture.item())
        #expect(item.type == "core.note")
        #expect(item.tier == destination.tier)
        #expect(item.body == "# Groceries\n\nmilk")
        #expect(item.title == "Groceries")
        #expect(fixture.creates.count == 1)
        #expect(!pad.isDirty)
    }

    @Test func offSendsNothing() async throws {
        let fixture = try await MarfaFixture(destination: .off)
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
        let fixture = try await MarfaFixture(destination: .feed, signedIn: false)
        defer { fixture.cleanUp() }
        fixture.pad.text = "not signed in"
        #expect(!fixture.pad.keepsInMarfa)
        #expect(!fixture.pause.isWaiting)
        #expect(fixture.fake.writes.isEmpty)
    }

    @Test func aPauseInTypingSendsTheLatestTextOnce() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        fixture.pad.text = "  \n"
        fixture.pause.fire()
        _ = await fixture.pad.marfaSending?.value
        #expect(fixture.pad.marfaLink == nil)
        #expect(fixture.fake.writes.isEmpty)
    }

    @Test func saveMovesAFeedPadToTheLibraryAndConfirms() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .library)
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
    @Test(arguments: [PadMarfaDestination.feed, .library])
    func saveWorksOnAPadWithNothingUnsent(_ destination: PadMarfaDestination) async throws {
        let fixture = try await MarfaFixture(destination: destination)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        fixture.pad.text = "quitting"
        #expect(await fixture.workspace.prepareToTerminate())
        #expect(try await fixture.item()?.body == "quitting")
        #expect(fixture.alerts.alerts.isEmpty)
    }

    @Test func newDraftSendsThePadAndStartsAFreshOne() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed, type: "core.journal")
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "unknown type"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(pad.error == PadMarfaProblem.typeNotAllowed.message)
        expectKeptOverExpiry(pad, text: "unknown type")
    }

    @Test func aPadWhoseCopyCouldNotOpenIsNotClearedWhenItExpires() async throws {
        let fixture = try await MarfaFixture(destination: .feed, openFailures: [CocoaError(.fileReadCorruptFile)],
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        // The fake moves the two edits queued behind the create onto the version its answer made.
        #expect(updates.map(\.baseVersion) == [1, 1, 3, 4])
    }

    @Test func theCopyForgetsWritesOnceThePadHandledTheirAnswers() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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

    @Test func aRenameTitlesTheItemAndHeadingMarksAreDropped() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "\n## Plan  \nsteps"
        #expect(pad.marfaTitle == "Plan")
        pad.pendingName = "Trip"
        #expect(pad.marfaTitle == "Trip")
        pad.pendingName = nil
        pad.text = String(repeating: "x", count: 300)
        #expect(pad.marfaTitle.count == 120)
    }
}

@MainActor
@Suite struct MarfaVersionTests {
    @Test func anotherDevicesChangeReloadsAPadWithNoUnsentText() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        #expect(item.tags == ["pad"])
        #expect(pad.error == nil)
        #expect(!pad.isDirty)
    }

    @Test(arguments: [("invalid_properties", PadMarfaProblem.refused), ("contract_mismatch", .needsUpdate)])
    func aRefusedChangeKeepsTheTextAndStopsSendingUntilSave(_ code: String, _ problem: PadMarfaProblem) async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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

    @Test func aConflictMovesThePadToTheCopyMarfaKept() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed, type: "core.journal")
        defer { fixture.cleanUp() }
        fixture.pad.text = "unknown type"
        fixture.pause.fire()
        _ = await fixture.pad.marfaSending?.value
        #expect(fixture.pad.error == PadMarfaProblem.typeNotAllowed.message)
        #expect(fixture.fake.writes.isEmpty)
    }

    /// What the owner's approval left out stays said while the server answers, until a sign-in that holds it all.
    @Test(arguments: [false, true])
    func aSignInWhoseApprovalLeftOutAScopeSaysSo(_ withCode: Bool) async throws {
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let library = fixture.library
        func signIn() async throws {
            if withCode { _ = try await library.startCodeSignIn().finish() } else { try await library.signInWithBrowser() }
            try await waitUntil("the copy to open") { library.copy != nil }
        }
        fixture.signIns.leftOut = ["core.note:write"]
        try await signIn()
        #expect(library.scopesLeftOut == ["core.note:write"])
        #expect(library.problem == .scopesLeftOut(["core.note:write"]))
        #expect(fixture.pad.error?.text == "Marfa didn’t allow PadPad to write core.note.")
        #expect(fixture.pad.error?.hint == "Sign in again and allow it to keep your pads in Marfa.")
        fixture.fake.send(Change(origin: .serverReachable, itemId: nil, edgeId: nil))
        await fixture.idle()
        #expect(library.problem == .scopesLeftOut(["core.note:write"]))
        fixture.signIns.leftOut = []
        try await signIn()
        #expect(library.scopesLeftOut.isEmpty)
        #expect(library.problem == nil)
    }

    /// The package adds `offline_access` to every request; PadPad can write without it, so it says nothing of it.
    @Test(arguments: [false, true])
    func aSignInLackingOnlyScopesPadPadDoesNotNeedSaysNothing(_ withCode: Bool) async throws {
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let library = fixture.library
        func signIn() async throws {
            if withCode { _ = try await library.startCodeSignIn().finish() } else { try await library.signInWithBrowser() }
            try await waitUntil("the copy to open") { library.copy != nil }
        }
        fixture.signIns.leftOut = ["offline_access"]
        try await signIn()
        #expect(library.scopesLeftOut.isEmpty)
        #expect(library.problem == nil)
        #expect(fixture.pad.error == nil)
        fixture.signIns.leftOut = ["offline_access", "core.note:write"]
        try await signIn()
        #expect(library.problem == .scopesLeftOut(["core.note:write"]))
        #expect(fixture.pad.error?.text == "Marfa didn’t allow PadPad to write core.note.")
    }

    @Test func aContractMismatchSaysPadPadNeedsAnUpdate() {
        #expect(PadMarfaProblem(MarfaError.contractMismatch(served: "1", expected: 0, status: 412, writeSent: false,
                                                            message: "", server: nil)) == .needsUpdate)
        #expect(PadMarfaProblem.needsUpdate.message.text == "PadPad needs an update to work with this Marfa.")
    }
}

@MainActor
@Suite struct MarfaTagTests {
    @Test func aCreateCarriesPadPadsTagThenTheDefaultTagsAndProperties() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        fixture.settings.setTags(["inbox", " pad ", "work"])
        try fixture.settings.setProperties(json: #"{"project": "alpha", "body": "replaced"}"#)
        let pad = fixture.pad
        pad.text = "tagged"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let item = try #require(try await fixture.item())
        #expect(item.tags == ["pad", "inbox", "work"])
        #expect(item.properties["project"]?.string == "alpha")
        #expect(item.body == "tagged")
        // Later edits send the title and text alone.
        pad.text = "tagged, edited"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let update = try #require(fixture.fake.writes.last { $0.kind == .updateItem })
        let sent = try #require(update.body["properties"]?.object)
        #expect(Set(sent.members.map(\.key)) == ["body", "title"])
    }

    @Test func listingsAndReopeningLeaveOutItemsWithoutPadPadsTag() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let other = try await fixture.fake.copy.items.create(Draft(type: "core.note", properties: ["body": "a note, not a pad"]))
        let otherID = try #require(other.itemId)
        let id = try await fixture.createSent("a pad")
        #expect(try await fixture.library.pads().map(\.id) == [id])
        #expect(try await fixture.library.searchPads("pad").map(\.id) == [id])
        #expect(try await fixture.library.pad(otherID) == nil)
        #expect(try await fixture.library.pad(id)?.body == "a pad")
    }

    @Test func changingTheTagAffectsNewPadsAndListingsOnly() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let old = try await fixture.createSent("old pad")
        fixture.settings.setTag("scratch")
        #expect(try await fixture.library.pads().isEmpty)
        #expect(try await fixture.library.pad(old) == nil)
        // The open pad keeps its item, and PadPad never takes the old tag away.
        pad.text = "old pad, edited"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        #expect(try await fixture.fake.copy.items.get(old)?.tags == ["pad"])
        pad.resetDocument()
        pad.text = "new pad"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let new = try #require(pad.marfaLink?.itemID)
        #expect(try await fixture.fake.copy.items.get(new)?.tags == ["scratch"])
        #expect(try await fixture.library.pads().map(\.id) == [new])
        #expect(!fixture.fake.writes.contains { $0.kind == .removeTag || $0.kind == .replaceTags })
    }

    @Test func theTagIsNeverEmpty() throws {
        let defaults = try #require(UserDefaults(suiteName: "pad-marfa-tag-\(UUID().uuidString)"))
        let settings = PadMarfaSettings(defaults: defaults)
        #expect(settings.tag == "pad")
        settings.setTag("  ")
        #expect(settings.tag == "pad")
        settings.setTag(" memo ")
        #expect(PadMarfaSettings(defaults: defaults).tag == "memo")
    }
}

@MainActor
@Suite struct MarfaSignOutTests {
    @Test func signingOutWithUnsentChangesAsksFirstAndKeepsThemWhenDeclined() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        fixture.store.unsent = (pads: 2, writes: 5)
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
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.text = "unsent"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        fixture.store.unsent = (pads: 1, writes: 2)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        fixture.signIns.failSignOut = true
        let result = await fixture.library.signOut { _ in true }
        #expect(result == .failed)
        #expect(!fixture.store.removed)
        #expect(fixture.library.isSignedIn)
        #expect(await fixture.library.workingCopy() != nil)
    }

    @Test func resetAppStopsWhenThePersonKeepsUnsentChanges() async throws {
        let fixture = try await MarfaFixture(destination: .library)
        defer { fixture.cleanUp() }
        fixture.store.unsent = (pads: 1, writes: 1)
        await fixture.workspace.resetApp()
        #expect(fixture.alerts.alerts == [.signOutUnsent(pads: 1)])
        #expect(fixture.settings.destination == .library)
        #expect(fixture.signIns.signOuts == 0)
        #expect(fixture.workspace.resetError == nil)
    }

    @Test func resetSignsOutAndRestoresEveryMarfaSetting() async throws {
        let fixture = try await MarfaFixture(destination: .library, type: "core.journal")
        defer { fixture.cleanUp() }
        fixture.settings.setTag("scratch")
        fixture.settings.setTags(["inbox"])
        try fixture.settings.setProperties(json: #"{"project": "alpha"}"#)
        let result = await fixture.library.reset { _ in true }
        #expect(result == .signedOut)
        #expect(fixture.signIns.signOuts == 1)
        let reread = PadMarfaSettings(defaults: fixture.defaults)
        for settings in [fixture.settings, reread] {
            #expect(settings.destination == .off)
            #expect(settings.server.isEmpty)
            #expect(settings.type == "core.note")
            #expect(settings.tag == "pad")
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

    @Test func theRedirectFollowsTheBundleIdentifier() {
        #expect(SystemPadSignIns(bundleIdentifier: "me.cyzr.pad", keychain: MemoryKeychain().keychain).redirectAddress
            == "me.cyzr.pad:/signed-in")
        #expect(SystemPadSignIns(bundleIdentifier: "me.cyzr.pad.dev", keychain: MemoryKeychain().keychain).redirectAddress
            == "me.cyzr.pad.dev:/signed-in")
    }

    @Test func padPadAsksOnlyToWriteThePadsType() {
        #expect(SystemPadSignIns.scopes(for: "core.note") == ["core.note:write"])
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
        let defaults = try #require(UserDefaults(suiteName: "pad-marfa-grant-\(UUID().uuidString)"))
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let first = try await fixture.serverItem("edit 1")
        let second = try await fixture.serverItem("edit 2")
        let id = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? nil : .accepted }
        for text in ["edit 1", "edit 2"] {
            pad.text = text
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("kept")
        await pad.saveAs(continuingFromShare: fromShare)
        let url = try #require(pad.url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "kept")
        expectStoppedSending(fixture)
    }

    @Test func saveAsCancelsTheSendTypingLeft() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .off, unsent: (pads: 1, writes: 2))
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
        let fixture = try await MarfaFixture(destination: .off)
        defer { fixture.cleanUp() }
        try await waitUntil("the library to read the store") { fixture.log.all.contains("unsent") }
        #expect(fixture.log.all == ["unsent"])
        #expect(fixture.library.isSignedIn)
        #expect(await fixture.library.workingCopy() == nil)
    }

    @Test func turningMarfaOnStartsTheLibrary() async throws {
        let fixture = try await MarfaFixture(destination: .off)
        defer { fixture.cleanUp() }
        try await waitUntil("the library to read the store") { fixture.log.all.contains("unsent") }
        fixture.settings.destination = .feed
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
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        fixture.settings.destination = .off
        try await waitUntil("the copy to close") { fixture.library.copy == nil && fixture.log.all.last == "unsent" }
        await fixture.library.switching?.value
        #expect(fixture.library.isSignedIn)
        #expect(!fixture.pad.keepsInMarfa)
        #expect(fixture.log.count("open") == 1)
        #expect(fixture.log.count("hydrate") == 1)
        await #expect(throws: MarfaError.self) { try await fixture.fake.copy.queue.all() }
    }

    @Test func turningMarfaOffLeavesAPadKeptThereAsALocalDraft() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("kept")
        #expect(!pad.isDirty)
        let id = try #require(pad.marfaLink?.itemID)
        fixture.settings.destination = .off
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
        fixture.settings.destination = .off
        try await waitUntil("the copy to close") { fixture.library.copy == nil }
        await fixture.library.switching?.value
        await fixture.library.keptWritesDrained()
        try await whileOff()
        fixture.settings.destination = .feed
        try await waitUntil("the copy to hydrate") { fixture.library.copy != nil && fixture.library.hasHydrated }
        await fixture.idle()
    }

    @Test func turningMarfaOffAndOnAgainGoesOnInTheSameItem() async throws {
        let fixture = try await MarfaFixture(destination: .feed, reopens: true)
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
        let fixture = try await MarfaFixture(destination: .feed, reopens: true)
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
        let fixture = try await MarfaFixture(destination: .feed, reopens: true)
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
        let fixture = try await MarfaFixture(destination: .feed, reopens: true)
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
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        fixture.settings.destination = .library
        #expect(fixture.library.switching == nil)
        #expect(fixture.library.copy != nil)
        #expect(fixture.log.count("open") == 1)
    }

    @Test func marfasProblemsShowOnlyWhileThePadChoosesMarfa() async throws {
        let off = try await MarfaFixture(destination: .off, failLookup: true)
        defer { off.cleanUp() }
        #expect(off.library.problem == .signedOut)
        #expect(off.pad.error == nil)
        let feed = try await MarfaFixture(destination: .feed, failLookup: true)
        defer { feed.cleanUp() }
        #expect(feed.library.problem == .signedOut)
        #expect(feed.pad.error == PadMarfaProblem.signedOut.message)
    }

    @Test func whileTheSignInIsRefusedAPadSaysItWaitsAndANewPadSaysWhy() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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

    @Test func aFailedHydrationAfterASetAsideIsTriedAgainAndThenSends() async throws {
        let failure = MarfaError.serverTooOld(served: "0.1", oldest: "0.2", message: "")
        let fixture = try await MarfaFixture(destination: .feed, openFailures: [MarfaSetAsideTests.damaged],
                                             hydrateFailures: [failure, failure])
        defer { fixture.cleanUp() }
        try await waitUntil("the carried writes to drain") { fixture.log.all.contains("drain") }
        #expect(fixture.log.all == ["open failed", "set aside", "open", "hydrate failed", "hydrate failed", "hydrate",
                                    "drain"])
        #expect(fixture.pad.error == PadMarfaProblem.copySetAside(keptEverything: true).message)
    }

    @Test func turningMarfaOnWhileKeptWritesDrainCancelsTheDrain() async throws {
        let fixture = try await MarfaFixture(destination: .off, unsent: (pads: 1, writes: 2), drain: .blocksFirst)
        defer { fixture.cleanUp() }
        try await waitUntil("the kept writes to start draining") { fixture.log.all.contains("drain") }
        fixture.settings.destination = .feed
        try await waitUntil("the copy to open") { fixture.library.copy != nil }
        #expect(Array(fixture.log.all.prefix(5)) == ["unsent", "open", "drain", "drain canceled", "open"])
    }

    @Test func theOffDrainHandsItsAnswersToThePad() async throws {
        let fixture = try await MarfaFixture(destination: .off, unsent: (pads: 1, writes: 1), drain: .real,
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
        let fixture = try await MarfaFixture(destination: .feed, openFailures: [MarfaSetAsideTests.damaged, MarfaSetAsideTests.damaged],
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
        var failLookup = false
        var leftOut: [String] = []
    }

    private let state: Mutex<State>

    init(server: Server?) {
        state = Mutex(State(server: server))
    }

    var signOuts: Int { state.withLock { $0.signOuts } }
    var failSignOut: Bool {
        get { state.withLock { $0.failSignOut } }
        set { state.withLock { $0.failSignOut = newValue } }
    }

    var failLookup: Bool {
        get { state.withLock { $0.failLookup } }
        set { state.withLock { $0.failLookup = newValue } }
    }

    func use(_ server: Server?) { state.withLock { $0.server = server } }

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
    func scopes(at address: URL) throws -> [String]? { nil }
    @MainActor func signInWithBrowser(to address: URL, type: String) async throws -> [String] { leftOut }

    func startCodeSignIn(to address: URL, type: String) async throws -> PadCodeSignIn {
        let leftOut = leftOut
        return PadCodeSignIn(code: "ABCD-EFGH", address: address, completeAddress: nil, expiresAt: .distantFuture,
                             finish: { leftOut })
    }

    func signOut(of address: URL) async throws -> SignOutOutcome {
        try state.withLock {
            if $0.failSignOut { throw URLError(.notConnectedToInternet) }
            $0.signOuts += 1
            $0.server = nil
        }
        return .endedAtServer
    }
}

/// What the library did to the store, in order: "unsent", "set aside", "open", "open failed", "hydrate",
/// "hydrate failed", "drain".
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
        }
        try await writeAfter?(queued)
        return queued
    }
}

/// How the fixture's library drains the copy.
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

    let fake: FakeCopy
    let library: PadMarfaLibrary
    let workspace: PadWorkspace
    let settings: PadMarfaSettings
    let signIns: ScriptedSignIns
    let log = EventLog()
    let store: ScriptedStore
    let reads = ScriptedReads()
    let answers = AnswerLog()
    let gate = AnswerGate()
    let pause = ManualPause()
    let alerts = AlertRecorder()
    let defaults: UserDefaults
    private let suite: String
    /// The folder the fixture's drafts and files are saved in.
    let root: URL

    var pad: PadDocument { workspace.quickPad }

    /// `unsent` is what the store holds before the library starts, `openFailures` what the first opens throw and
    /// `hydrateFailures` what the first hydrations throw. `before` runs on the fake before the library starts.
    /// Unless `hydrates` is false, it waits for the copy to hydrate when Marfa is on.
    ///
    /// `relaunching` starts PadPad again over an earlier fixture's copy and settings, as after quitting: a new
    /// workspace and library, the same queue, defaults and recovered drafts. The earlier library hears nothing more.
    ///
    /// With `reopens`, closing the copy leaves the fake open, so turning Marfa off and on again opens it again, and
    /// the store's unsent writes are read from its queue.
    init(destination: PadMarfaDestination, type: String = PadMarfaSettings.defaultType, signedIn: Bool = true,
         failLookup: Bool = false, unsent: (pads: Int, writes: Int) = (0, 0), openFailures: [any Error] = [],
         setAside: Bool = true,
         hydrateFailures: [any Error] = [], drain: FixtureDrain = .logged, reopens: Bool = false,
         relaunching previous: MarfaFixture? = nil,
         before: (@MainActor (FakeCopy) async throws -> Void)? = nil, hydrates: Bool = true) async throws {
        let fake: FakeCopy
        if let previous {
            suite = previous.suite
            defaults = previous.defaults
            root = previous.root
            fake = previous.fake
            previous.silence()
            settings = PadMarfaSettings(defaults: defaults)
            settings.destination = destination
        } else {
            suite = "pad-marfa-tests-\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suite))
            defaults.setLifecyclePreferences(saveAutomatically: false)
            root = FileManager.default.temporaryDirectory.appending(path: suite)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            fake = WorkingCopy.fake(itemTypes: [Self.noteType])
            settings = PadMarfaSettings(defaults: defaults)
            settings.server = "https://marfa.example.com"
            settings.destination = destination
            settings.setType(type)
        }
        self.fake = fake
        signIns = ScriptedSignIns(server: signedIn ? try Server(url: URL(string: settings.server)!, key: "test-key") : nil)
        signIns.failLookup = failLookup
        let log = log
        store = ScriptedStore(log: log)
        store.unsent = unsent
        store.setAside = setAside
        if reopens { store.queue = { try await fake.copy.queue.all() } }
        let failures = Mutex(openFailures)
        let hydrationFailures = Mutex(hydrateFailures)
        let blocked = Mutex(drain == .blocksFirst)
        let reads = reads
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
                                  hydrator: { _, _ in
                                      if let failure = hydrationFailures.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                                          log.record("hydrate failed")
                                          throw failure
                                      }
                                      log.record("hydrate")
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
                                  reader: { copy, id in try await reads.read(id, in: copy) },
                                  closer: { copy in if !reopens { await copy.close() } },
                                  queueReader: { copy in try await reads.readQueue(of: copy) },
                                  writer: { copy, write in try await reads.queue(write, in: copy) },
                                  retryDelay: { _ in .zero })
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
    var recovered: [PadDocument] { workspace.documents.filter { $0.url == nil } }

    var creates: [QueuedWrite] { fake.writes.filter { $0.kind == .createItem } }

    /// The updates queued on `id`.
    func updates(on id: String) -> [QueuedWrite] {
        fake.writes.filter { $0.kind == .updateItem && $0.itemId == id }
    }

    /// An item of PadPad's that the server took, as the copy a conflict makes would be.
    func serverItem(_ body: String) async throws -> String {
        let write = try await fake.copy.items.create(Draft(type: "core.note", properties: ["body": .string(body)],
                                                           tags: ["pad"], tier: .feed))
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

    /// The writes the copy's queue still holds.
    func queued() async throws -> [QueuedWrite] {
        try await fake.copy.queue.all()
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }
}

/// The answers the pad was told about, in order.
@MainActor
final class AnswerLog {
    private(set) var all: [PadMarfaAnswer] = []

    func record(_ answers: [PadMarfaAnswer]) { all += answers }
    func contains(_ write: String) -> Bool { all.contains { $0.id == write } }
}

