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
        try await eventually { pad.text.isEmpty && !pad.isBusy }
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
        let expected: [PadAlert] = explained ? [] : [.draftInMarfa(clearing: pad.drafts.clearingDescription)]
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
        #expect(updates.map(\.baseVersion) == [0, 0, 3, 4])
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
        try await eventually { pad.text == "theirs" }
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
        try await eventually { pad.marfaLink?.refused == true }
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
        try await eventually { pad.marfaLink?.refused == true }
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
        try await eventually { pad.marfaLink?.itemID == "kept-copy" }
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

    func use(_ server: Server?) { state.withLock { $0.server = server } }

    func server(at address: URL) throws -> Server? { state.withLock { $0.server } }
    func scopes(at address: URL) throws -> [String]? { nil }
    @MainActor func signInWithBrowser(to address: URL, type: String) async throws {}

    func startCodeSignIn(to address: URL, type: String) async throws -> PadCodeSignIn {
        PadCodeSignIn(code: "ABCD-EFGH", address: address, completeAddress: nil, expiresAt: .distantFuture, finish: {})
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

/// Stands in for the store's files: what it holds unsent, and whether it was removed.
final class ScriptedStore: Sendable {
    private struct State {
        var unsent = (pads: 0, writes: 0)
        var removed = false
    }

    private let state = Mutex(State())

    var unsent: (pads: Int, writes: Int) {
        get { state.withLock { $0.unsent } }
        set { state.withLock { $0.unsent = newValue } }
    }

    var removed: Bool { state.withLock { $0.removed } }

    var files: PadMarfaLibrary.StoreFiles {
        PadMarfaLibrary.StoreFiles(
            unsent: { [self] _ in
                let unsent = self.unsent
                return PadMarfaLibrary.Unsent(pads: unsent.pads, writes: unsent.writes,
                                              remove: { self.state.withLock { $0.removed = true } })
            },
            setAside: { _ in })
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
    let store = ScriptedStore()
    let pause = ManualPause()
    let alerts = AlertRecorder()
    let defaults: UserDefaults
    private let suite: String
    private let root: URL

    var pad: PadDocument { workspace.quickPad }

    init(destination: PadMarfaDestination, type: String = PadMarfaSettings.defaultType, signedIn: Bool = true) async throws {
        suite = "pad-marfa-tests-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.setLifecyclePreferences(saveAutomatically: false)
        root = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fake = WorkingCopy.fake(itemTypes: [Self.noteType])
        self.fake = fake
        settings = PadMarfaSettings(defaults: defaults)
        settings.server = "https://marfa.example.com"
        settings.destination = destination
        settings.setType(type)
        signIns = ScriptedSignIns(server: signedIn ? try Server(url: URL(string: settings.server)!, key: "test-key") : nil)
        library = PadMarfaLibrary(settings: settings, signIns: signIns, store: root.appending(path: "copy.sqlite"),
                                  files: store.files, opener: { _, _ in fake.copy }, hydrator: { _, _ in },
                                  drainer: { _ in })
        workspace = PadWorkspace(settings: AppSettings(defaults: defaults), defaults: defaults, presentsWindows: false,
                                 defaultFolder: root, presentAlert: alerts.present, marfa: library)
        pad.marfaPause = pause
        library.start()
        guard signedIn else { return }
        _ = await library.workingCopy()
        try await eventually { [library] in library.hasHydrated }
        pause.cancel()
    }

    var creates: [QueuedWrite] { fake.writes.filter { $0.kind == .createItem } }

    /// The quick pad's item as the copy holds it.
    func item() async throws -> Item? {
        guard let id = pad.marfaLink?.itemID else { return nil }
        return try await fake.copy.items.get(id)
    }

    func drain() async throws {
        _ = try await fake.copy.queue.drain()
    }

    /// Types `text`, lets the pause send it, and lets the server take it, so the item is at version 1.
    func createSent(_ text: String) async throws -> String {
        pad.text = text
        pause.fire()
        _ = await pad.marfaSending?.value
        try await drain()
        return try #require(pad.marfaLink?.itemID)
    }

    /// Changes the item as another device would: the server takes the change and the copy holds its answer.
    func editElsewhere(_ id: String, body: String) async throws {
        let held = try #require(try await fake.copy.items.get(id))
        _ = try await fake.copy.items.update(id, Edit(properties: ["body": .string(body)], baseVersion: held.version))
        try await drain()
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }
}

/// Waits, a turn of the main actor at a time, until `condition` holds.
@MainActor
func eventually(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    for _ in 0..<2_000 {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("the condition never held", sourceLocation: sourceLocation)
}
