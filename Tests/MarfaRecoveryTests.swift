import Foundation
import Marfa
import MarfaTesting
import Testing
@testable import Pad

/// Every write PadPad queues ends with Marfa taking it, or with PadPad showing its text again.
@MainActor
@Suite struct MarfaRecoveryTests {
    nonisolated static let refused = Verdict.refused(Refusal(reason: "refused", code: "invalid_properties"))
    nonisolated static let start = Date(timeIntervalSince1970: 1_790_113_017)

    /// Queues `text` as a new pad's create, then clears the pad after its draft expired.
    private func queueAndClear(_ text: String, in fixture: MarfaFixture) async throws -> QueuedWrite {
        let pad = fixture.pad
        pad.drafts.explainedClearing = true
        fixture.fake.verdict = { _ in nil }
        pad.text = text
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let create = try #require(fixture.creates.last)
        pad.close(now: Self.start)
        pad.showCurrent(now: Self.start.addingTimeInterval(901))
        try #require(pad.text.isEmpty)
        try #require(pad.marfaLink == nil)
        return create
    }

    @Test func aRefusedWriteAfterTheDraftClearedComesBackAsADraft() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let create = try await queueAndClear("words Marfa refused", in: fixture)
        fixture.fake.verdict = { _ in Self.refused }
        try await fixture.drain()
        try await waitUntil("the text to open as a draft") { fixture.recovered.count == 1 }
        let draft = try #require(fixture.recovered.first)
        #expect(draft.text == "words Marfa refused")
        #expect(draft.isDirty)
        #expect(draft.marfaLink == nil)
        #expect(draft.error == PadMessage(text: "Marfa didn’t take this draft.", hint: "Marfa refused it. Save it to keep it."))
        #expect(draft.draftStatus == "Not saved.")
        #expect(fixture.pad.text.isEmpty)
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == create.id } == false)
    }

    @Test func aBlockedWriteOnTheCurrentPadKeepsItsTextAndNeverClears() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("accepted")
        fixture.fake.verdict = { $0.kind == .updateItem ? .blocked(reason: .failingAlone) : .accepted }
        pad.text = "blocked words"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let blocked = try #require(fixture.updates(on: id).last)
        try await fixture.drain()
        try await waitUntil("the pad to stop sending") { pad.marfaLink?.refused == true }
        await fixture.library.recoveriesFinished()
        #expect(pad.error == PadMarfaProblem.refused.message)
        #expect(pad.draftStatus == "Marfa didn’t take this pad. Save sends it again.")
        #expect(fixture.recovered.isEmpty)
        #expect(try await fixture.queued().contains { $0.id == blocked.id })
        pad.drafts.explainedClearing = true
        pad.close(now: Self.start)
        pad.showCurrent(now: Self.start.addingTimeInterval(901))
        #expect(pad.text == "blocked words")
        #expect(pad.isDirty)
        // Save takes the blocked write out of the queue and sends the whole text again.
        fixture.fake.verdict = { _ in .accepted }
        await pad.saveToMarfa()
        try await fixture.drain()
        #expect(try await fixture.queued().contains { $0.id == blocked.id } == false)
        #expect(try await fixture.item()?.body == "blocked words")
        #expect(!pad.isDirty)
        #expect(fixture.recovered.isEmpty)
    }

    @Test(arguments: [Verdict.blocked(reason: .failingAlone), .dead])
    func aWriteMarfaDoesNotTakeAfterARelaunchComesBackOnce(_ verdict: Verdict) async throws {
        let first = try await MarfaFixture(setup: .feed)
        defer { first.cleanUp() }
        first.fake.verdict = { _ in nil }
        first.pad.text = "typed before quitting"
        first.pause.fire()
        _ = await first.pad.marfaSending?.value
        #expect(await first.workspace.prepareToTerminate())
        let second = try await MarfaFixture(setup: .feed, relaunching: first)
        #expect(second.pad.text.isEmpty)
        second.fake.verdict = { _ in verdict }
        try await second.drain()
        try await waitUntil("the text to open as a draft") { second.recovered.count == 1 }
        #expect(second.recovered.first?.text == "typed before quitting")
        await second.library.recoveriesFinished()
        // The next launch opens the kept draft, and nothing in the queue opens another.
        let third = try await MarfaFixture(setup: .feed, relaunching: second)
        await third.library.recoveriesFinished()
        #expect(third.recovered.map(\.text) == ["typed before quitting"])
        #expect(third.workspace.recoveredDrafts.all().count == 1)
    }

    @Test func aDeadWriteOnAnEarlierPadComesBackWithoutTouchingTheQuickPad() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("first pad")
        fixture.fake.verdict = { $0.kind == .updateItem ? nil : .accepted }
        pad.text = "first pad, more"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        pad.newFile()
        try await waitUntil("a new pad to start") { pad.text.isEmpty && !pad.isBusy }
        pad.text = "second pad"
        fixture.fake.verdict = { $0.kind == .updateItem && $0.itemId == id ? .dead : .accepted }
        try await fixture.drain()
        try await waitUntil("the earlier text to open as a draft") { fixture.recovered.count == 1 }
        #expect(fixture.recovered.first?.text == "first pad, more")
        #expect(fixture.recovered.first?.error?.hint == "PadPad couldn’t send it. Save it to keep it.")
        #expect(pad.text == "second pad")
        await fixture.library.recoveriesFinished()
        fixture.library.recoverSoon()
        await fixture.library.recoveriesFinished()
        #expect(fixture.recovered.count == 1)
    }

    @Test func aTitleRenamedElsewhereIsSentAsReadOnTheVersionThePadTypedOn() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.pendingName = "Plan"
        let id = try await fixture.createSent("# Plan\n\nbody")
        try #require(pad.rename(to: "Plan B"))
        pad.text = "# Plan\n\nbody, more"
        try await renameElsewhere(id, to: "Trip", in: fixture)
        _ = await pad.reconcileWithMarfa()?.value
        #expect(pad.marfaTitle == "Plan B")
        #expect(pad.text == "# Plan\n\nbody, more")
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let update = try #require(fixture.updates(on: id).last)
        #expect(update.baseVersion == 1)
        #expect(update.body["properties"]?.object?["title"]?.string == "Plan B")
    }

    @Test func aCleanPadTakesATitleRenamedElsewhere() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("# Plan\n\nbody")
        try await renameElsewhere(id, to: "Trip", in: fixture)
        try await waitUntil("the pad to take the new title") { pad.marfaTitle == "Trip" }
        #expect(!pad.isDirty)
        let sent = fixture.updates(on: id).count
        pad.text = "# Plan\n\nbody, more"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let update = try #require(fixture.updates(on: id).dropFirst(sent).first)
        #expect(update.body["properties"]?.object?["title"] == nil)
        try await fixture.drain()
        #expect(try await fixture.item()?.title == "Trip")
    }

    private func renameElsewhere(_ id: String, to title: String, in fixture: MarfaFixture) async throws {
        let held = try #require(try await fixture.fake.copy.items.get(id))
        let write = try await fixture.fake.copy.items.update(id, Edit(properties: ["title": .string(title)],
                                                                      baseVersion: held.version))
        try await fixture.drain()
        try await fixture.heard(write.id)
        fixture.fake.send(Change(origin: .server(event: "item.updated", cursor: "1"), itemId: id, edgeId: nil))
    }

    @Test func aWriteUnansweredWhenMarfaTurnedOffComesBackIfMarfaRefusesItAfterTheDraftCleared() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        pad.drafts.explainedClearing = true
        fixture.fake.verdict = { _ in nil }
        pad.text = "typed before Off"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let create = try #require(fixture.creates.last)
        try await turnOff(fixture)
        pad.close(now: Self.start)
        pad.showCurrent(now: Self.start.addingTimeInterval(901))
        try #require(pad.text.isEmpty)
        // While Off, PadPad hears the answer only when it opens the store to send what it kept.
        fixture.fake.verdict = { _ in Self.refused }
        try await fixture.drain()
        fixture.library.start()
        await fixture.library.keptWritesDrained()
        #expect(fixture.recovered.map(\.text) == ["typed before Off"])
        #expect(try await fixture.queued().contains { $0.id == create.id } == false)
    }

    private func turnOff(_ fixture: MarfaFixture) async throws {
        fixture.settings.setup = .off
        try await waitUntil("the copy to close") { fixture.library.copy == nil }
        await fixture.library.switching?.value
        await fixture.library.keptWritesDrained()
    }

    /// Shows the text of a create Marfa refused after its draft cleared, as a draft of its own.
    private func recoverRefused(_ text: String, in fixture: MarfaFixture) async throws -> QueuedWrite {
        let create = try await queueAndClear(text, in: fixture)
        fixture.fake.verdict = { _ in Self.refused }
        try await fixture.drain()
        try await waitUntil("the text to open as a draft") { fixture.recovered.count == 1 }
        await fixture.library.recoveriesFinished()
        return create
    }

    /// Refuses an edit to a pad Marfa holds while the pad is hidden. The pad keeps the text.
    private func refuseAnEdit(in fixture: MarfaFixture) async throws -> QueuedWrite {
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        fixture.fake.verdict = { $0.kind == .updateItem ? Self.refused : .accepted }
        pad.text = "kept\nrefused words"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let refused = try #require(fixture.updates(on: id).last)
        try await fixture.drain()
        try await waitUntil("the pad to stop sending") { pad.marfaLink?.refused == true }
        await fixture.library.recoveriesFinished()
        try #require(fixture.recovered.isEmpty)
        return refused
    }

    @Test func aRefusedPadTurnedOffKeepsItsTextOnDiskBeforeItClears() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let refused = try await refuseAnEdit(in: fixture)
        try await turnOff(fixture)
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == ["kept\nrefused words"])
        #expect(fixture.recovered.map(\.text) == ["kept\nrefused words"])
        #expect(pad.text == "kept\nrefused words")
        #expect(try await fixture.queued().contains { $0.id == refused.id } == false)
        pad.drafts.explainedClearing = true
        pad.close(now: Self.start)
        pad.showCurrent(now: Self.start.addingTimeInterval(10_000))
        #expect(pad.text.isEmpty)
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == ["kept\nrefused words"])
    }

    @Test func aRefusedPadTurnedOffDropsTheRefusedMessageAndSendsItsTextWhenMarfaTurnsOnAgain() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await refuseAnEdit(in: fixture)
        let id = try #require(pad.marfaLink?.itemID)
        try await turnOff(fixture)
        try #require(fixture.recovered.map(\.text) == ["kept\nrefused words"])
        #expect(pad.error == nil)
        #expect(pad.marfaLink?.refused == false)
        // Turning Marfa on again goes on in the same item with all of the pad's text, without Save.
        fixture.fake.verdict = { _ in .accepted }
        fixture.settings.setup = .feed
        await fixture.library.switching?.value
        try await waitUntil("the copy to hydrate") { fixture.library.hasHydrated }
        fixture.pause.fire()
        await fixture.idle()
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(id)?.body == "kept\nrefused words")
        #expect(pad.marfaLink?.itemID == id)
    }

    @Test(arguments: [PadUnsavedChangesDecision.save, .discard])
    func decidingTheDraftOfARefusedPadsTextLetsThePadClear(_ decision: PadUnsavedChangesDecision) async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let refused = try await refuseAnEdit(in: fixture)
        try breakRecoveredDrafts(in: fixture)
        try await turnOff(fixture)
        let draft = try #require(fixture.recovered.first)
        #expect(draft.text == "kept\nrefused words")
        // The draft couldn't be kept on disk, so the pad and the queue still hold the text.
        #expect(draft.error?.hint == "Marfa refused it. PadPad couldn’t keep a copy on this Mac. Save it to keep it.")
        #expect(try await fixture.queued().contains { $0.id == refused.id })
        pad.drafts.explainedClearing = true
        pad.close(now: Self.start)
        pad.showCurrent(now: Self.start.addingTimeInterval(10_000))
        #expect(pad.text == "kept\nrefused words")
        draft.resolveUnsavedChanges = { decision }
        await draft.closeFileWindow()
        #expect(pad.marfaLink?.failed.isEmpty != false)
        #expect(pad.error == nil)
        pad.close(now: Self.start.addingTimeInterval(10_000))
        pad.showCurrent(now: Self.start.addingTimeInterval(20_000))
        #expect(pad.text.isEmpty)
    }

    @Test func aRefusedPadDoesNotClearWhileItHoldsTheOnlyCopyOfItsText() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await refuseAnEdit(in: fixture)
        // Turning off can't read the store, so only the pad shows the refused text.
        let queue = fixture.store.queue
        fixture.store.queue = { throw CancellationError() }
        try await turnOff(fixture)
        #expect(fixture.recovered.isEmpty)
        pad.drafts.explainedClearing = true
        pad.close(now: Self.start)
        pad.showCurrent(now: Self.start.addingTimeInterval(10_000))
        #expect(pad.text == "kept\nrefused words")
        // The next look through the store shows the text in a draft of its own, and the pad then clears as a draft does.
        fixture.store.queue = queue
        fixture.library.start()
        await fixture.library.keptWritesDrained()
        #expect(fixture.recovered.map(\.text) == ["kept\nrefused words"])
        #expect(fixture.workspace.recoveredDrafts.all().count == 1)
        pad.close(now: Self.start.addingTimeInterval(10_000))
        pad.showCurrent(now: Self.start.addingTimeInterval(20_000))
        #expect(pad.text.isEmpty)
    }

    /// Puts a file where the recovered drafts' folder goes, so no draft can be kept on disk.
    private func breakRecoveredDrafts(in fixture: MarfaFixture) throws {
        try Data().write(to: fixture.workspace.recoveredDrafts.folder)
    }

    @Test(arguments: [PadUnsavedChangesDecision.discard, .save])
    func aDraftThatCouldNotBeKeptOnDiskOpensOnlyOnce(_ decision: PadUnsavedChangesDecision) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        try breakRecoveredDrafts(in: fixture)
        let create = try await recoverRefused("not on disk", in: fixture)
        // Its writes stay in the queue while the draft isn't on disk.
        #expect(try await fixture.queued().contains { $0.id == create.id })
        let draft = try #require(fixture.recovered.first)
        draft.resolveUnsavedChanges = { decision }
        await draft.closeFileWindow()
        #expect(!fixture.workspace.documents.contains { $0 === draft })
        fixture.library.recoverSoon()
        await fixture.library.recoveriesFinished()
        #expect(fixture.recovered.isEmpty)
        #expect(try await fixture.queued().contains { $0.id == create.id } == false)
    }

    /// Queues an edit to `id` as another of PadPad's pads would have, which Marfa refuses.
    private func refusedEdit(_ id: String, _ body: String, in fixture: MarfaFixture) async throws -> QueuedWrite {
        fixture.fake.verdict = { _ in Self.refused }
        let held = try #require(try await fixture.fake.copy.items.get(id))
        return try await fixture.fake.copy.items.updateAsRead(id, Edit(properties: ["body": .string(body)],
                                                                       baseVersion: held.version))
    }

    /// A draft whose first write to disk failed shows some of an item's writes; a later look finds more of them.
    @Test(arguments: [false, true])
    func aLaterLookWithMoreWritesForAnOpenDraftShowsAllOfTheirText(_ edited: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await fixture.serverItem("base")
        try breakRecoveredDrafts(in: fixture)
        _ = try await refusedEdit(id, "first", in: fixture)
        _ = try await refusedEdit(id, "first and second", in: fixture)
        try await fixture.drain()
        try await waitUntil("the text to open as a draft") { fixture.recovered.count == 1 }
        await fixture.library.recoveriesFinished()
        let draft = try #require(fixture.recovered.first)
        #expect(draft.text == "first and second")
        if edited { draft.text = "first and second, edited" }
        let third = try await refusedEdit(id, "first, second and third", in: fixture)
        try await fixture.drain()
        try FileManager.default.removeItem(at: fixture.workspace.recoveredDrafts.folder)
        fixture.library.recoverSoon()
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == third.id } == false)
        // What the open draft shows stays as it is, since the person may be editing it, and the rest opens in a draft
        // of its own. Both are kept on disk before any of the writes leave the queue.
        let shown = edited ? "first and second, edited" : "first and second"
        #expect(fixture.recovered.map(\.text) == [shown, "first, second and third"])
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == ["first and second", "first, second and third"])
        // Deciding the first draft never deletes the only copy of the third write's text.
        draft.resolveUnsavedChanges = { .discard }
        await draft.closeFileWindow()
        #expect(fixture.recovered.map(\.text) == ["first, second and third"])
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == ["first, second and third"])
    }

    @Test func discardingADraftOpenedAtLaunchBeforeAnyLookLetsItsWritesGo() async throws {
        let first = try await MarfaFixture(setup: .feed)
        defer { first.cleanUp() }
        let workspace = first.workspace
        // The draft is kept on disk, but PadPad stops before it takes the writes out of the queue.
        first.library.onFailure = { recovery in
            _ = workspace.recover(recovery)
            return nil
        }
        let create = try await recoverRefused("shown, then a crash", in: first)
        // Signed out, so nothing looks through the queue before the person discards the draft.
        let second = try await MarfaFixture(setup: .feed, signedIn: false, relaunching: first)
        let draft = try #require(second.recovered.first)
        draft.resolveUnsavedChanges = { .discard }
        await draft.closeFileWindow()
        #expect(second.workspace.recoveredDrafts.all().isEmpty)
        let third = try await MarfaFixture(setup: .feed, relaunching: second)
        await third.library.recoveriesFinished()
        #expect(third.recovered.isEmpty)
        #expect(try await third.queued().contains { $0.id == create.id } == false)
    }

    @Test(arguments: [PadUnsavedChangesDecision.discard, .cancel])
    func closingAnEmptiedRecoveredDraftAsksFirst(_ decision: PadUnsavedChangesDecision) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        _ = try await recoverRefused("emptied", in: fixture)
        let draft = try #require(fixture.recovered.first)
        var asked = 0
        draft.resolveUnsavedChanges = {
            asked += 1
            return decision
        }
        draft.text = ""
        await draft.closeFileWindow()
        #expect(asked == 1)
        #expect(fixture.recovered.contains { $0 === draft } == (decision == .cancel))
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == (decision == .cancel ? ["emptied"] : []))
        let relaunched = try await MarfaFixture(setup: .feed, relaunching: fixture)
        await relaunched.library.recoveriesFinished()
        #expect(relaunched.recovered.map(\.text) == (decision == .cancel ? ["emptied"] : []))
    }

    @Test(arguments: [false, true])
    func quittingKeepsARecoveredDraftOnDiskAndOpensItAgainAtLaunch(_ emptied: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        _ = try await recoverRefused("kept through a quit", in: fixture)
        let draft = try #require(fixture.recovered.first)
        var asked = 0
        draft.resolveUnsavedChanges = {
            asked += 1
            return .discard
        }
        draft.text = emptied ? "" : "kept through a quit, edited"
        #expect(await fixture.workspace.prepareToTerminate())
        #expect(asked == 0)
        let expected = emptied ? "kept through a quit" : "kept through a quit, edited"
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == [expected])
        let relaunched = try await MarfaFixture(setup: .feed, relaunching: fixture)
        await relaunched.library.recoveriesFinished()
        #expect(relaunched.recovered.map(\.text) == [expected])
    }

    /// Another window cancels the quit after an emptied recovered draft on disk agreed to it.
    @Test func aCanceledQuitKeepsAnEmptiedRecoveredDraft() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        _ = try await recoverRefused("emptied, then a canceled quit", in: fixture)
        let draft = try #require(fixture.recovered.first)
        draft.text = ""
        let file = fixture.root.appending(path: "Open.md")
        try "open file".write(to: file, atomically: true, encoding: .utf8)
        fixture.workspace.open(file)
        let window = try #require(fixture.workspace.documents.first { $0.url != nil })
        window.text = "open file, unsaved"
        window.resolveUnsavedChanges = { .cancel }
        #expect(await fixture.workspace.prepareToTerminate() == false)
        #expect(fixture.recovered.contains { $0 === draft })
        await fixture.library.recoveriesFinished()
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == ["emptied, then a canceled quit"])
        let relaunched = try await MarfaFixture(setup: .feed, relaunching: fixture)
        await relaunched.library.recoveriesFinished()
        #expect(relaunched.recovered.map(\.text) == ["emptied, then a canceled quit"])
    }

    /// The folder can't be written, Marfa refuses an edit to the quick pad, and Marfa turns off: the refused text opens
    /// in a draft that isn't on disk. Then the quick pad discards its own copy of that text with New Draft.
    private func discardThePadsCopyOfTextADraftShowsOnlyInMemory(
        in fixture: MarfaFixture) async throws -> (refused: QueuedWrite, draft: PadDocument) {
        let refused = try await refuseAnEdit(in: fixture)
        try breakRecoveredDrafts(in: fixture)
        try await turnOff(fixture)
        let draft = try #require(fixture.recovered.first)
        try #require(draft.text == "kept\nrefused words")
        try #require(fixture.workspace.recoveredDrafts.all().isEmpty)
        let pad = fixture.pad
        pad.resolveUnsavedChanges = { .discard }
        pad.newFile()
        try await waitUntil("the new draft to start") { !pad.isBusy }
        try #require(pad.text.isEmpty)
        try #require(pad.marfaLink == nil)
        return (refused, draft)
    }

    @Test(arguments: [PadUnsavedChangesDecision.cancel, .discard, .save])
    func quittingAsksForADraftNotOnDiskAfterThePadDiscardedItsCopy(_ decision: PadUnsavedChangesDecision) async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let (refused, draft) = try await discardThePadsCopyOfTextADraftShowsOnlyInMemory(in: fixture)
        // The draft holds the only other copy of the text, so its write stays in the queue.
        #expect(!fixture.settings.settledWrites.contains(refused.id))
        #expect(try await fixture.queued().contains { $0.id == refused.id })
        var asked = 0
        draft.resolveUnsavedChanges = {
            asked += 1
            return decision
        }
        #expect(await fixture.workspace.prepareToTerminate() == (decision != .cancel))
        #expect(asked == 1)
        switch decision {
        case .cancel:
            #expect(fixture.recovered.contains { $0 === draft })
            // PadPad stops without quitting, as after a crash, and the text opens again at launch.
            let relaunched = try await MarfaFixture(setup: .off, reopens: true, relaunching: fixture)
            await relaunched.library.keptWritesDrained()
            #expect(relaunched.recovered.map(\.text) == ["kept\nrefused words"])
        case .save:
            let url = try #require(draft.url)
            #expect(try String(contentsOf: url, encoding: .utf8) == "kept\nrefused words")
            #expect(fixture.settings.settledWrites.contains(refused.id))
        case .discard:
            #expect(fixture.settings.settledWrites.contains(refused.id))
            let relaunched = try await MarfaFixture(setup: .off, reopens: true, relaunching: fixture)
            await relaunched.library.keptWritesDrained()
            #expect(relaunched.recovered.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func signingOutCountsTextAnOpenDraftShowsOnlyInMemory(_ resetting: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        _ = try await discardThePadsCopyOfTextADraftShowsOnlyInMemory(in: fixture)
        if resetting {
            await fixture.workspace.resetApp()
            #expect(fixture.alerts.alerts == [.signOutUnsent(pads: 1)])
            #expect(fixture.signIns.signOuts == 0)
        } else {
            var asked: Int?
            let result = await fixture.library.signOut { pads in
                asked = pads
                return false
            }
            #expect(result == .kept)
            #expect(asked == 1)
        }
    }

    @Test(arguments: [PadUnsavedChangesDecision.discard, .cancel])
    func quittingAsksBeforeLettingGoOfAnEmptiedDraftNotOnDisk(_ decision: PadUnsavedChangesDecision) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        try breakRecoveredDrafts(in: fixture)
        let create = try await recoverRefused("emptied, not on disk", in: fixture)
        let draft = try #require(fixture.recovered.first)
        draft.text = ""
        var asked = 0
        draft.resolveUnsavedChanges = {
            asked += 1
            return decision
        }
        #expect(await fixture.workspace.prepareToTerminate() == (decision == .discard))
        #expect(asked == 1)
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == create.id } == (decision == .cancel))
    }

    /// Discarding the edits to a draft on disk, at a quit that can't write them, keeps the draft as it is on disk.
    @Test func discardingEditsAtQuitKeepsTheDraftOnDisk() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        _ = try await recoverRefused("kept on disk", in: fixture)
        try #require(fixture.workspace.recoveredDrafts.all().map(\.text) == ["kept on disk"])
        let draft = try #require(fixture.recovered.first)
        draft.text = "kept on disk, edited"
        let folder = fixture.workspace.recoveredDrafts.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        var asked = 0
        draft.resolveUnsavedChanges = {
            asked += 1
            return .discard
        }
        #expect(await fixture.workspace.prepareToTerminate())
        #expect(asked == 1)
        // Only the edits go: the window shows the draft as it is on disk, and still holds it.
        #expect(draft.recoveredDraft?.text == "kept on disk")
        #expect(draft.text == "kept on disk")
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == ["kept on disk"])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        let relaunched = try await MarfaFixture(setup: .feed, relaunching: fixture)
        await relaunched.library.recoveriesFinished()
        #expect(relaunched.recovered.map(\.text) == ["kept on disk"])
    }

    /// Every way a write leaves the queue goes through one guard: none lets go of text a window shows only in memory.
    @Test(arguments: PadMarfaRelease.allCases)
    func noReleaseLetsGoOfAWriteADraftShowsOnlyInMemory(_ reason: PadMarfaRelease) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        try breakRecoveredDrafts(in: fixture)
        let create = try await recoverRefused("only in memory", in: fixture)
        let draft = try #require(fixture.recovered.first)
        fixture.library.settle([create.id], because: reason)
        #expect(!fixture.settings.settledWrites.contains(create.id))
        fixture.library.recoverSoon()
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == create.id })
        // Once a quit writes the draft to disk, the same release lets the write go.
        try FileManager.default.removeItem(at: fixture.workspace.recoveredDrafts.folder)
        draft.resolveUnsavedChanges = { .cancel }
        #expect(await fixture.workspace.prepareToTerminate())
        try #require(draft.recoveredDraftOnDisk)
        fixture.library.settle([create.id], because: reason)
        #expect(fixture.settings.settledWrites.contains(create.id))
    }

    @Test func aDraftThatCouldNotBeKeptOnDiskSaysSoAndKeepsItsWritesUntilItIs() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        try breakRecoveredDrafts(in: fixture)
        let create = try await recoverRefused("not on disk yet", in: fixture)
        let draft = try #require(fixture.recovered.first)
        #expect(draft.error == PadMessage(text: "Marfa didn’t take this draft.",
                                          hint: "Marfa refused it. PadPad couldn’t keep a copy on this Mac. Save it to keep it."))
        fixture.library.recoverSoon()
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == create.id })
        #expect(fixture.recovered.count == 1)
        // Once the folder can be written, the next look keeps the draft, and only then do its writes leave the queue.
        try FileManager.default.removeItem(at: fixture.workspace.recoveredDrafts.folder)
        fixture.library.recoverSoon()
        await fixture.library.recoveriesFinished()
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == ["not on disk yet"])
        #expect(draft.error == PadMessage(text: "Marfa didn’t take this draft.", hint: "Marfa refused it. Save it to keep it."))
        fixture.library.recoverSoon()
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == create.id } == false)
        #expect(fixture.recovered.count == 1)
    }

    @Test func aDraftMarfaDidNotTakeIsKeptOnDiskAndOpensAgainAtLaunch() async throws {
        let first = try await MarfaFixture(setup: .feed)
        defer { first.cleanUp() }
        let create = try await recoverRefused("words Marfa refused", in: first)
        let kept = first.workspace.recoveredDrafts.all()
        #expect(kept.map(\.text) == ["words Marfa refused"])
        #expect(kept.first?.id == create.id)
        #expect(kept.first?.reason == "Marfa refused it.")
        #expect(try await first.queued().contains { $0.id == create.id } == false)
        // PadPad stops without quitting, as after a crash.
        let second = try await MarfaFixture(setup: .feed, relaunching: first)
        await second.library.recoveriesFinished()
        #expect(second.recovered.map(\.text) == ["words Marfa refused"])
        let draft = try #require(second.recovered.first)
        #expect(draft.isDirty)
        #expect(draft.error == PadMessage(text: "Marfa didn’t take this draft.", hint: "Marfa refused it. Save it to keep it."))
    }

    @Test func aDraftShownJustBeforeACrashOpensOnceAtLaunch() async throws {
        let first = try await MarfaFixture(setup: .feed)
        defer { first.cleanUp() }
        let workspace = first.workspace
        // The draft opens and is kept on disk, but PadPad stops before it takes the writes out of the queue.
        first.library.onFailure = { recovery in
            _ = workspace.recover(recovery)
            return nil
        }
        let create = try await recoverRefused("shown, then a crash", in: first)
        #expect(try await first.queued().contains { $0.id == create.id })
        let second = try await MarfaFixture(setup: .feed, relaunching: first)
        await second.library.recoveriesFinished()
        second.library.recoverSoon()
        await second.library.recoveriesFinished()
        #expect(second.recovered.map(\.text) == ["shown, then a crash"])
        #expect(try await second.queued().contains { $0.id == create.id } == false)
        #expect(second.workspace.recoveredDrafts.all().count == 1)
    }

    @Test func savingARecoveredDraftAsAFileDeletesItsKeptCopy() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        _ = try await recoverRefused("saved after all", in: fixture)
        let draft = try #require(fixture.recovered.first)
        draft.save()
        let url = try #require(draft.url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "saved after all")
        #expect(fixture.workspace.recoveredDrafts.all().isEmpty)
        let relaunched = try await MarfaFixture(setup: .feed, relaunching: fixture)
        #expect(relaunched.recovered.isEmpty)
    }

    @Test(arguments: [PadUnsavedChangesDecision.discard, .cancel])
    func closingARecoveredDraftDeletesItsKeptCopyOnlyWhenThePersonDiscardsIt(
        _ decision: PadUnsavedChangesDecision) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        _ = try await recoverRefused("closed", in: fixture)
        let draft = try #require(fixture.recovered.first)
        draft.resolveUnsavedChanges = { decision }
        await draft.closeFileWindow()
        #expect(fixture.workspace.documents.contains { $0 === draft } == (decision == .cancel))
        #expect(fixture.workspace.recoveredDrafts.all().count == (decision == .cancel ? 1 : 0))
    }

    @Test func resetAppKeepsRecoveredDrafts() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        _ = try await recoverRefused("kept through a reset", in: fixture)
        await fixture.workspace.resetApp()
        #expect(fixture.workspace.resetError == nil)
        #expect(fixture.recovered.map(\.text) == ["kept through a reset"])
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == ["kept through a reset"])
    }

    /// A later edit carries all of the pad's text, so the refused one costs nothing: the pad keeps sending and says
    /// nothing.
    @Test func aRefusedEditWhoseTextIsSafeLeavesThePadAsItIs() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("one")
        fixture.fake.verdict = { _ in nil }
        for text in ["one, two", "three"] {
            pad.text = text
            fixture.pause.fire()
            await fixture.idle()
        }
        let first = try #require(fixture.updates(on: id).first)
        let recovery = PadMarfaRecovery(id: first.id, writes: [first.id], itemID: id, createFailed: false,
                                        failure: .refused(needsUpdate: false, message: nil), title: nil, body: nil)
        #expect(pad.takeMarfaFailure(recovery) == true)
        #expect(pad.marfaLink?.refused == false)
        #expect(pad.marfaLink?.itemID == id)
        #expect(pad.error == nil)
        #expect(!pad.isDirty)
    }

    /// An edit waiting on a create Marfa refused is refused with it, so its text isn't safe even before its own answer.
    @Test func anEditWaitingOnARefusedCreateDoesNotCount() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.fake.verdict = { _ in nil }
        for text in ["one", "one, two"] {
            pad.text = text
            fixture.pause.fire()
            await fixture.idle()
        }
        let create = try #require(fixture.creates.last)
        let id = try #require(create.itemId)
        let edit = try #require(fixture.updates(on: id).last)
        try #require(edit.dependsOn.contains(create.id))
        let link = try #require(pad.marfaLink)
        let fields = try #require(link.fields)
        let library = fixture.library
        #expect(library.latest(on: id, among: link.writes, fields: fields)?.body == "one, two")
        fixture.reads.queueShows = { write in
            var shown = write
            if write.id == create.id { shown.verdict = Self.refused }
            return shown
        }
        let working = try #require(await library.workingCopy())
        _ = try await library.queuedWrites(in: working)
        #expect(library.safeFields(on: id, among: link.writes, fields: fields).body == nil)
        #expect(!pad.marfaHoldsText())
    }

    /// A refusal the library heard settles the write, so a read of the queue taken before the refusal, which still shows
    /// the write unanswered, doesn't bring its text back.
    @Test func aRefusalStandsAgainstAnOlderQueueRead() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.fake.verdict = { _ in nil }
        for text in ["one", "one, two"] {
            pad.text = text
            fixture.pause.fire()
            await fixture.idle()
        }
        let create = try #require(fixture.creates.last)
        let id = try #require(create.itemId)
        let link = try #require(pad.marfaLink)
        let fields = try #require(link.fields)
        let library = fixture.library
        #expect(library.latest(on: id, among: link.writes, fields: fields)?.body == "one, two")
        fixture.reads.queueAfter = {
            fixture.reads.queueAfter = nil
            fixture.fake.verdict = { _ in Self.refused }
            try await fixture.drain()
            try await waitUntil("the pad to hear the refusal") { fixture.answers.contains(create.id) }
        }
        let working = try #require(await library.workingCopy())
        _ = try await library.queuedWrites(in: working)
        #expect(library.safeFields(on: id, among: link.writes, fields: fields).body == nil)
    }

    @Test func savingAgainAfterARefusedCreateLeavesTheOldItemBehind() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.fake.verdict = { _ in nil }
        pad.text = "first"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let create = try #require(fixture.creates.last)
        let old = try #require(create.itemId)
        pad.text = "first, more"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let update = try #require(fixture.updates(on: old).last)
        _ = pad.marfaAnswered([PadMarfaAnswer(id: create.id, kind: .createItem, itemID: old, verdict: Self.refused)])
        try #require(pad.marfaLink?.refused == true)
        await pad.saveToMarfa()
        #expect(fixture.creates.count == 2)
        // The update to the old item fails with its create, after the pad sent all of its text to the new one.
        let later = PadMarfaRecovery(id: update.id, writes: [update.id], itemID: old, createFailed: false,
                                     failure: .refused(needsUpdate: false, message: nil), title: nil, body: nil)
        #expect(pad.takeMarfaFailure(later) == true)
        #expect(pad.marfaLink?.refused == false)
        #expect(pad.error == nil)
    }

    /// A pad on item `id` whose update Marfa answered with a spent key, after the person saved it again.
    private func saveAfterASpentKey(_ fixture: MarfaFixture, on id: String) async throws -> QueuedWrite {
        let pad = fixture.pad
        fixture.fake.verdict = { $0.kind == .updateItem ? .blocked(reason: .keySpent) : .accepted }
        pad.text = "kept\nstuck"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let stuck = try #require(fixture.updates(on: id).last)
        try await fixture.send()
        try await waitUntil("the pad to stop sending") { pad.marfaLink?.refused == true }
        await fixture.library.recoveriesFinished()
        fixture.fake.verdict = { _ in .accepted }
        await pad.saveToMarfa()
        let save = try #require(fixture.updates(on: id).last)
        try await fixture.drain()
        try await fixture.heard(save.id)
        try #require(!pad.isDirty)
        return stuck
    }

    @Test func aWriteStuckWithASpentKeyIsWithdrawnOnceItsTextIsShown() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("kept")
        let stuck = try await saveAfterASpentKey(fixture, on: id)
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == stuck.id } == false)
        let held = try #require(try await fixture.fake.copy.items.get(id))
        #expect(held.body == "kept\nstuck")
        #expect(pad.text == "kept\nstuck")
        pad.text += "\nlater"
        fixture.pause.fire()
        await fixture.idle()
        let next = try #require(fixture.updates(on: id).last)
        #expect(next.baseVersion == held.version)
    }

    @Test func signingOutCountsNoWriteStuckWithASpentKeyWhoseTextWasShown() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let id = try await fixture.createSent("kept")
        _ = try await saveAfterASpentKey(fixture, on: id)
        var asked: Int?
        let result = await fixture.library.signOut { pads in
            asked = pads
            return true
        }
        #expect(result == .signedOut)
        #expect(asked == nil)
    }

    /// A closed store doesn't say what a write depends on, so a shown write still unanswered counts, even behind a
    /// stuck one.
    @Test func aShownWriteMarfaAnsweredWithoutTakingCostsNothingToLose() {
        let writes = [
            UnsentWrite(id: "stuck", kind: "updateItem", itemId: "a", body: "", verdict: "blocked"),
            UnsentWrite(id: "behind", kind: "updateItem", itemId: "a", body: "", verdict: nil),
            UnsentWrite(id: "refused", kind: "createItem", itemId: "b", body: "", verdict: "refused"),
            UnsentWrite(id: "waiting", kind: "updateItem", itemId: "c", body: "", verdict: nil),
            UnsentWrite(id: "shown", kind: "updateItem", itemId: "c", body: "", verdict: "blocked"),
        ]
        let losing = PadMarfaLibrary.Unsent.losing(writes, settled: ["stuck", "behind", "waiting", "shown"])
        #expect(losing.map(\.id) == ["behind", "refused", "waiting"])
        #expect(PadMarfaLibrary.Unsent.pads(losing) == 3)
    }

    /// The folder can't be written while Marfa is off, so the refused text opens in a draft that isn't on disk. Once
    /// the folder can be written and Marfa is on again, a later look keeps that draft before the quick pad answers, and
    /// the pad goes on in its item with all of its text.
    @Test func aLaterLookKeepsADraftOfThePadsTextOnceMarfaIsOnAgain() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let refused = try await refuseAnEdit(in: fixture)
        let id = try #require(pad.marfaLink?.itemID)
        try breakRecoveredDrafts(in: fixture)
        try await turnOff(fixture)
        let draft = try #require(fixture.recovered.first)
        try #require(!draft.recoveredDraftOnDisk)
        try FileManager.default.removeItem(at: fixture.workspace.recoveredDrafts.folder)
        fixture.fake.verdict = { _ in .accepted }
        fixture.settings.setup = .feed
        await fixture.library.switching?.value
        try await waitUntil("the copy to hydrate") { fixture.library.hasHydrated }
        await fixture.library.recoveriesFinished()
        #expect(draft.recoveredDraftOnDisk)
        #expect(fixture.workspace.recoveredDrafts.all().map(\.text) == ["kept\nrefused words"])
        #expect(try await fixture.queued().contains { $0.id == refused.id } == false)
        #expect(fixture.recovered.count == 1)
        #expect(pad.marfaLink?.refused == false)
        #expect(pad.error == nil)
        fixture.pause.fire()
        await fixture.idle()
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(id)?.body == "kept\nrefused words")
        #expect(pad.marfaLink?.itemID == id)
    }

    /// A recovered draft not on disk is discarded at a quit, and a later window cancels the quit.
    @Test func aCanceledQuitAfterDiscardingADraftNotOnDiskShowsNoneOfItsText() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        try breakRecoveredDrafts(in: fixture)
        _ = try await recoverRefused("discarded, then a canceled quit", in: fixture)
        let draft = try #require(fixture.recovered.first)
        draft.resolveUnsavedChanges = { .discard }
        let file = fixture.root.appending(path: "Open.md")
        try "open file".write(to: file, atomically: true, encoding: .utf8)
        fixture.workspace.open(file)
        let window = try #require(fixture.workspace.documents.first { $0.url != nil })
        window.text = "open file, unsaved"
        window.resolveUnsavedChanges = { .cancel }
        #expect(await fixture.workspace.prepareToTerminate() == false)
        #expect(draft.recoveredDraft == nil)
        #expect(draft.text.isEmpty)
        #expect(!draft.isDirty)
        #expect(draft.error == nil)
    }

    /// The look lets writes go through the same guard as every other path, saying why: the draft is on disk, or it
    /// isn't and nothing goes.
    @Test(arguments: [true, false])
    func theLookSaysWhyTheWritesOfADraftMayLeaveTheQueue(_ onDisk: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let workspace = fixture.workspace
        var reasons: [PadMarfaRelease?] = []
        fixture.library.onFailure = { recovery in
            let reason = workspace.recover(recovery)
            reasons.append(reason)
            return reason
        }
        if !onDisk { try breakRecoveredDrafts(in: fixture) }
        let create = try await recoverRefused("kept on disk", in: fixture)
        if onDisk {
            #expect(reasons == [.keptOnDisk])
            #expect(try await fixture.queued().contains { $0.id == create.id } == false)
        } else {
            #expect(!reasons.isEmpty && reasons.allSatisfy { $0 == nil })
            #expect(try await fixture.queued().contains { $0.id == create.id })
        }
        #expect(!fixture.settings.settledWrites.contains(create.id))
    }

    /// Save on a refused pad lets the refused write go only once the write that carries all of its text is queued.
    @Test func saveOnARefusedPadKeepsTheRefusedWriteUntilItsTextIsQueuedAgain() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let refused = try await refuseAnEdit(in: fixture)
        let id = try #require(pad.marfaLink?.itemID)
        let sent = fixture.updates(on: id).count
        fixture.reads.before = { _ in throw CancellationError() }
        await pad.saveToMarfa()
        #expect(fixture.updates(on: id).count == sent)
        #expect(!fixture.settings.settledWrites.contains(refused.id))
        #expect(pad.marfaLink?.refused == true)
        #expect(pad.marfaLink?.failed.contains(refused.id) == true)
        #expect(pad.notice != "Saved to Marfa")
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == refused.id })
        // Once the text is queued again, the refused write goes.
        fixture.reads.before = nil
        fixture.fake.verdict = { _ in .accepted }
        await pad.saveToMarfa()
        #expect(fixture.updates(on: id).count == sent + 1)
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == refused.id } == false)
        #expect(pad.marfaLink?.refused == false)
        #expect(pad.notice == "Saved to Marfa")
    }

    @Test func quittingKeepsTheNameOfARenamedRecoveredDraft() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        _ = try await recoverRefused("renamed before a quit", in: fixture)
        let draft = try #require(fixture.recovered.first)
        #expect(draft.recoveredDraftQuitQuestion == nil)
        #expect(draft.rename(to: "Trip notes"))
        // A rename alone is an edit the file on disk doesn't hold yet.
        #expect(draft.recoveredDraftQuitQuestion == .saveEdits)
        #expect(await fixture.workspace.prepareToTerminate())
        #expect(fixture.workspace.recoveredDrafts.all().map(\.title) == ["Trip notes"])
        let relaunched = try await MarfaFixture(setup: .feed, relaunching: fixture)
        await relaunched.library.recoveriesFinished()
        #expect(relaunched.recovered.map(\.pendingName) == ["Trip notes"])
        #expect(relaunched.recovered.map(\.text) == ["renamed before a quit"])
    }

    /// Types `text` and lets the pause queue it, then returns the update the pad queued.
    /// Edits the pad and sends the edit. `renamed` renames the pad too, so an edit after a conflict doesn't only
    /// continue the conflicted body, which the fake can't model.
    private func queueUpdate(_ text: String, renamed: Bool = false, in fixture: MarfaFixture) async throws
        -> QueuedWrite {
        fixture.pad.text = text
        if renamed { try #require(fixture.pad.rename(to: text)) }
        fixture.pause.fire()
        await fixture.idle()
        return try #require(fixture.fake.writes.last { $0.kind == .updateItem })
    }

    /// Refuses `write` while the next send reads the pad's item, and lets the pad hear it before the read returns.
    private func refuseDuringTheNextRead(_ write: QueuedWrite, in fixture: MarfaFixture) {
        fixture.reads.after = { _ in
            fixture.reads.after = nil
            fixture.fake.verdict = { $0.id == write.id ? Self.refused : nil }
            try await fixture.drain()
            try await waitUntil("the pad to stop sending") {
                fixture.pad.marfaLink?.refused == true && fixture.pad.marfaLink?.failed.contains(write.id) == true
            }
        }
    }

    /// Closes the pad and shows it after its time away.
    private func clearAfterExpiry(_ pad: PadDocument) {
        pad.drafts.explainedClearing = true
        pad.close(now: Self.start)
        pad.showCurrent(now: Self.start.addingTimeInterval(901))
    }

    /// A typing send waits on the item read while Marfa refuses an earlier write. The send still queues the text, but
    /// the pad stays unsaved, and once Marfa refuses that write too, the pad keeps its text through its time away.
    @Test func aRefusalDuringATypingSendLeavesThePadUnsavedAndUncleared() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("Trip")
        fixture.fake.verdict = { _ in nil }
        let first = try await queueUpdate("Trip\none", in: fixture)
        refuseDuringTheNextRead(first, in: fixture)
        let second = try await queueUpdate("Trip\none\ntwo", in: fixture)
        try #require(second.id != first.id)
        #expect(pad.marfaLink?.refused == true)
        #expect(pad.isDirty)
        fixture.fake.verdict = { _ in Self.refused }
        try await fixture.drain()
        try await fixture.heard(second.id)
        await fixture.library.recoveriesFinished()
        #expect(pad.isDirty)
        #expect(pad.error == PadMarfaProblem.refused.message)
        clearAfterExpiry(pad)
        #expect(pad.text == "Trip\none\ntwo")
        #expect(try await fixture.queued().contains { $0.id == second.id })
        #expect(fixture.recovered.isEmpty)
    }

    /// Save on a refused pad waits on the item read while Marfa refuses a write that was still unanswered. The pad
    /// stays refused and unsaved, says so instead of confirming, and keeps its text through its time away.
    @Test func aRefusalDuringSaveKeepsThePadRefusedUnconfirmedAndUncleared() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await fixture.createSent("Trip")
        fixture.fake.verdict = { _ in nil }
        let first = try await queueUpdate("Trip\none", in: fixture)
        let second = try await queueUpdate("Trip\none\ntwo", in: fixture)
        // Typed before the refusal and not sent yet, so no write carries all of the text and the refusal stops the pad.
        pad.text = "Trip\none\ntwo\nthree"
        fixture.fake.verdict = { $0.id == first.id ? Self.refused : nil }
        try await fixture.drain()
        try await fixture.heard(first.id)
        await fixture.library.recoveriesFinished()
        try #require(pad.marfaLink?.refused == true)
        try #require(pad.marfaLink?.failed.contains(second.id) == false)
        refuseDuringTheNextRead(second, in: fixture)
        await pad.saveToMarfa()
        await fixture.idle()
        let resend = try #require(fixture.fake.writes.last { $0.kind == .updateItem })
        try #require(resend.id != second.id)
        #expect(pad.marfaLink?.refused == true)
        #expect(pad.isDirty)
        #expect(pad.error == PadMarfaProblem.refused.message)
        #expect(pad.notice != "Saved to Marfa")
        fixture.fake.verdict = { _ in Self.refused }
        try await fixture.drain()
        try await fixture.heard(resend.id)
        await fixture.library.recoveriesFinished()
        #expect(pad.isDirty)
        clearAfterExpiry(pad)
        #expect(pad.text == "Trip\none\ntwo\nthree")
        #expect(fixture.recovered.isEmpty)
    }

    /// Clearing lets go of the pad's writes, so writes Marfa didn't take keep the pad whether or not it looks saved.
    @Test func aPadHoldingWritesMarfaDidNotTakeNeverClearsEvenWhenItLooksSaved() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let refused = try await refuseAnEdit(in: fixture)
        pad.savedText = pad.text
        clearAfterExpiry(pad)
        #expect(pad.text == "kept\nrefused words")
        #expect(pad.marfaLink?.failed.contains(refused.id) == true)
        #expect(try await fixture.queued().contains { $0.id == refused.id })
    }

    /// The person deletes the text Marfa refused, so what the pad shows is safe in Marfa again and the pad clears,
    /// letting the refused write go without a draft of its own.
    @Test func refusedTextThePersonEditedAwayDoesNotKeepThePad() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let refused = try await refuseAnEdit(in: fixture)
        pad.text = "kept"
        try #require(pad.marfaHoldsText())
        clearAfterExpiry(pad)
        await fixture.idle()
        await fixture.library.recoveriesFinished()
        #expect(pad.text.isEmpty)
        #expect(pad.marfaLink == nil)
        #expect(fixture.recovered.isEmpty)
        #expect(try await !fixture.queued().contains { $0.id == refused.id })
    }

    /// The person takes back an edit while its send waits on the item read, so the pad looks saved, and the pad comes
    /// back after its time away. It doesn't clear while the send is on its way.
    @Test func aPadDoesNotClearWhileASendIsOnItsWay() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip")
        let document = pad.documentID
        fixture.reads.after = { _ in
            fixture.reads.after = nil
            pad.text = "Trip"
            clearAfterExpiry(pad)
        }
        pad.text = "Trip\nmore"
        fixture.pause.fire()
        await fixture.idle()
        #expect(pad.documentID == document)
        #expect(pad.text == "Trip")
        #expect(pad.marfaLink?.itemID == id)
    }

    /// A recovered draft named for its title is discarded at a quit, and a later window cancels the quit.
    @Test func aCanceledQuitAfterDiscardingADraftNotOnDiskShowsNoneOfItsName() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        try breakRecoveredDrafts(in: fixture)
        fixture.pad.pendingName = "Trip notes"
        _ = try await recoverRefused("the renamed pad's text", in: fixture)
        let draft = try #require(fixture.recovered.first)
        try #require(draft.pendingName == "Trip notes")
        draft.resolveUnsavedChanges = { .discard }
        try openFileThatCancelsTheQuit(in: fixture)
        #expect(await fixture.workspace.prepareToTerminate() == false)
        #expect(draft.text.isEmpty)
        #expect(draft.pendingName == nil)
    }

    /// A renamed and edited draft on disk can't be written at a quit, and the person discards the changes. The draft
    /// shows the text and name its file holds if a later window cancels the quit.
    @Test func discardingChangesAtAQuitBringsBackTheDraftsName() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        fixture.pad.pendingName = "Trip notes"
        _ = try await recoverRefused("the renamed pad's text", in: fixture)
        let draft = try #require(fixture.recovered.first)
        try #require(draft.recoveredDraftOnDisk)
        try #require(draft.rename(to: "Other name"))
        draft.text = "the renamed pad's text, edited"
        try FileManager.default.removeItem(at: fixture.workspace.recoveredDrafts.folder)
        try breakRecoveredDrafts(in: fixture)
        try #require(draft.recoveredDraftQuitQuestion == .saveEdits)
        draft.resolveUnsavedChanges = { .discard }
        try openFileThatCancelsTheQuit(in: fixture)
        #expect(await fixture.workspace.prepareToTerminate() == false)
        #expect(draft.text == "the renamed pad's text")
        #expect(draft.pendingName == "Trip notes")
    }

    /// The quick pad holds writes Marfa refused, whose text a recovered draft not on disk also shows, with Marfa on.
    /// The person discards both at a quit, and a later window cancels it. Nothing sends the blank over the item.
    @Test func aCanceledQuitNeverSendsADiscardedPadOverItsItem() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let refused = try await refuseAnEdit(in: fixture)
        let id = try #require(pad.marfaLink?.itemID)
        try breakRecoveredDrafts(in: fixture)
        try await turnOff(fixture)
        let draft = try #require(fixture.recovered.first)
        try #require(!draft.recoveredDraftOnDisk)
        fixture.fake.verdict = { _ in .accepted }
        fixture.settings.setup = .feed
        await fixture.library.switching?.value
        try await waitUntil("the copy to hydrate") { fixture.library.hasHydrated }
        await fixture.library.recoveriesFinished()
        await fixture.idle()
        try #require(pad.keepsInMarfa)
        try #require(pad.marfaLink?.failed.contains(refused.id) == true)
        pad.resolveUnsavedChanges = { .discard }
        draft.resolveUnsavedChanges = { .discard }
        try openFileThatCancelsTheQuit(in: fixture)
        #expect(await fixture.workspace.prepareToTerminate() == false)
        #expect(pad.text.isEmpty)
        if fixture.pause.isWaiting { fixture.pause.fire() }
        await fixture.idle()
        try await fixture.drain()
        #expect(try await fixture.fake.copy.items.get(id)?.body == "kept")
        #expect(!fixture.updates(on: id).contains { $0.body["properties"]?.object?["body"]?.string == "" })
    }

    /// The body of a pad's write, if it carries one.
    private func body(of write: QueuedWrite?) -> String? {
        write?.body["properties"]?.object?["body"]?.string
    }

    /// Marfa answers the pad's first edit with a copy the copy hasn't read yet, and refuses the next edit to the item
    /// the pad left. That edit carries the only copy of the pad's text, so it stays in the queue and the pad doesn't
    /// clear, until the pad sends its text to Marfa's copy.
    @Test func aRefusalAfterAConflictKeepsTheEditUntilThePadSendsToMarfasCopy() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let copy = try await fixture.serverItem("edit 1")
        fixture.reads.hidden = [copy]
        let id = try await fixture.createSent("mine")
        fixture.fake.verdict = { _ in nil }
        let first = try await queueUpdate("edit 1", in: fixture)
        let second = try await queueUpdate("edit 2", renamed: true, in: fixture)
        fixture.fake.verdict = { $0.id == first.id ? .conflicted(siblingId: copy, fields: ["body"]) : Self.refused }
        try await fixture.drain()
        try await fixture.heard(second.id)
        await fixture.library.recoveriesFinished()
        await fixture.idle()
        #expect(pad.marfaLink?.itemID == copy)
        #expect(!fixture.settings.settledWrites.contains(second.id))
        pad.drafts.explainedClearing = true
        pad.close(now: Self.start)
        await fixture.idle()
        pad.showCurrent(now: Self.start.addingTimeInterval(901))
        #expect(pad.text == "edit 2")
        #expect(fixture.recovered.isEmpty)
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == second.id })
        #expect(fixture.updates(on: id).count == 2)
        // Once the copy reads Marfa's copy, the pad sends its text there, and the refused edit can go.
        fixture.fake.verdict = { _ in .accepted }
        fixture.reads.hidden = []
        fixture.fake.send(Change(origin: .server(event: "item.created", cursor: "2"), itemId: copy, edgeId: nil))
        try await waitUntil("the pad to adopt Marfa's copy") { pad.marfaLink?.awaitingCopy == false }
        if fixture.pause.isWaiting { fixture.pause.fire() }
        await fixture.idle()
        #expect(body(of: fixture.updates(on: copy).last) == "edit 2")
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == second.id } == false)
    }

    /// The pad follows Marfa's copy, which the copy hasn't read yet, and the person saves. While Save reads the copy,
    /// Marfa refuses the edit to the item the pad left, and the save writes nothing. The edit carries the only copy of
    /// the pad's text in the queue, so it stays until the pad sends its text to Marfa's copy.
    @Test func aRefusalHeardDuringSaveKeepsTheEditUntilThePadSendsToMarfasCopy() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let copy = try await fixture.serverItem("edit 1")
        fixture.reads.hidden = [copy]
        _ = try await fixture.createSent("mine")
        fixture.fake.verdict = { _ in nil }
        let first = try await queueUpdate("edit 1", in: fixture)
        let second = try await queueUpdate("edit 2", renamed: true, in: fixture)
        fixture.fake.verdict = { $0.id == first.id ? .conflicted(siblingId: copy, fields: ["body"]) : nil }
        try await fixture.drain()
        try await fixture.heard(first.id)
        await fixture.idle()
        try #require(pad.marfaLink?.itemID == copy)
        fixture.reads.before = { id in
            guard id == copy else { return }
            fixture.reads.before = nil
            fixture.fake.verdict = { $0.id == second.id ? Self.refused : nil }
            try await fixture.drain()
            try await waitUntil("the pad to hear the refused edit") { fixture.answers.contains(second.id) }
            await fixture.library.recoveriesFinished()
        }
        await pad.saveToMarfa()
        await fixture.idle()
        await fixture.library.recoveriesFinished()
        #expect(!fixture.settings.settledWrites.contains(second.id))
        #expect(try await fixture.queued().contains { $0.id == second.id })
        #expect(pad.text == "edit 2")
        #expect(pad.notice != "Saved to Marfa")
        // Once the copy reads Marfa's copy, the pad sends its text there, and the refused edit can go.
        fixture.fake.verdict = { _ in .accepted }
        fixture.reads.hidden = []
        fixture.fake.send(Change(origin: .server(event: "item.created", cursor: "2"), itemId: copy, edgeId: nil))
        try await waitUntil("the pad to adopt Marfa's copy") { pad.marfaLink?.awaitingCopy == false }
        if fixture.pause.isWaiting { fixture.pause.fire() }
        await fixture.idle()
        #expect(body(of: fixture.updates(on: copy).last) == "edit 2")
        await fixture.library.recoveriesFinished()
        #expect(try await fixture.queued().contains { $0.id == second.id } == false)
    }

    /// Marfa refuses the pad's first write before the pad learns of it, and a look through the queue runs then. The
    /// refusal is still the pad's: the pad says Marfa didn't take it, and no draft of its own opens with the same text.
    @Test func aRefusalHeardBeforeThePadLearnsOfItsWriteIsThePads() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.reads.writeAfter = { write in
            fixture.reads.writeAfter = nil
            fixture.fake.verdict = { _ in Self.refused }
            try await fixture.drain()
            try await waitUntil("the pad to hear the refusal") { fixture.answers.contains(write.id) }
            await fixture.library.recoveriesFinished()
        }
        pad.text = "Trip"
        fixture.pause.fire()
        await fixture.idle()
        await fixture.library.recoveriesFinished()
        #expect(fixture.recovered.isEmpty)
        #expect(pad.marfaLink?.refused == true)
        #expect(pad.error == PadMarfaProblem.refused.message)
        #expect(pad.text == "Trip")
    }

    /// A rename changes the item's title, so it is sent after the pause like typing.
    @Test func renamingAPadKeptInMarfaSendsTheName() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nbody")
        #expect(pad.rename(to: "Holiday"))
        #expect(fixture.pause.isWaiting)
        fixture.pause.fire()
        await fixture.idle()
        #expect(fixture.updates(on: id).last?.body["properties"]?.object?["title"]?.string == "Holiday")
    }

    /// Renaming or changing the format of a pad Marfa refused leaves it saying so, since it still isn't sending.
    @Test func renamingARefusedPadKeepsItsMessage() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        _ = try await refuseAnEdit(in: fixture)
        try #require(pad.error == PadMarfaProblem.refused.message)
        #expect(pad.rename(to: "Holiday"))
        #expect(pad.error == PadMarfaProblem.refused.message)
        let other: PadFormat = pad.currentFormat == .txt ? .md : .txt
        await pad.changeFormat(to: other)
        try #require(pad.currentFormat == other)
        #expect(pad.error == PadMarfaProblem.refused.message)
    }

    /// Renaming a pad deleted in Marfa leaves it saying so, since only Save keeps it.
    @Test func renamingAPadDeletedElsewhereKeepsItsMessage() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("doomed")
        _ = try await fixture.fake.copy.items.delete(id)
        try await fixture.drain()
        pad.text = "doomed, still typing"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try #require(pad.error == PadDocument.deletedElsewhere)
        #expect(pad.rename(to: "Holiday"))
        #expect(pad.error == PadDocument.deletedElsewhere)
    }

    /// Hiding a pad renamed since its last send queues the name, even though its text didn't change.
    @Test func hidingARenamedPadSendsTheName() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip\nbody")
        #expect(pad.rename(to: "Holiday"))
        fixture.pause.cancel()
        pad.close(now: Self.start)
        await fixture.idle()
        #expect(fixture.updates(on: id).last?.body["properties"]?.object?["title"]?.string == "Holiday")
    }

    /// Text typed just before Marfa turns Off is queued before the copy closes, so it reaches the item.
    @Test func turningMarfaOffSendsTheTextTypedJustBefore() async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("Trip")
        pad.text = "Trip\ntyped just before Off"
        try #require(fixture.pause.isWaiting)
        try await turnOff(fixture)
        #expect(body(of: fixture.updates(on: id).last) == "Trip\ntyped just before Off")
        #expect(!pad.keepsInMarfa)
        #expect(!fixture.pause.isWaiting)
    }

    /// A renamed pad whose create Marfa refused is emptied by Discard at a quit. It starts over: no name, no error.
    @Test func discardingARefusedRenamedPadAtAQuitStartsItOver() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.fake.verdict = { _ in Self.refused }
        pad.text = "Trip"
        try #require(pad.rename(to: "Holiday"))
        fixture.pause.fire()
        await fixture.idle()
        try await fixture.drain()
        try await waitUntil("the pad to stop sending") { pad.marfaLink?.refused == true }
        await fixture.library.recoveriesFinished()
        try #require(pad.error == PadMarfaProblem.refused.message)
        pad.resolveUnsavedChanges = { .discard }
        #expect(await fixture.workspace.prepareToTerminate())
        #expect(pad.text.isEmpty)
        #expect(pad.pendingName == nil)
        #expect(pad.error == nil)
        #expect(pad.marfaLink == nil)
    }

    /// Discard at a quit puts back the text the pad showed when it last sent. Nothing is sent while PadPad quits.
    @Test func nothingIsScheduledToSendDuringAQuit() async throws {
        let fixture = try await MarfaFixture(setup: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let copy = try await fixture.serverItem("edit 1")
        fixture.reads.hidden = [copy]
        _ = try await fixture.createSent("mine")
        fixture.fake.verdict = { $0.kind == .updateItem ? .conflicted(siblingId: copy, fields: ["body"]) : .accepted }
        _ = try await queueUpdate("edit 1", in: fixture)
        try await fixture.drain()
        try await waitUntil("the pad to follow Marfa's copy") { pad.marfaLink?.itemID == copy }
        await fixture.idle()
        pad.text = "edit 2"
        pad.resolveUnsavedChanges = { .discard }
        #expect(await fixture.workspace.prepareToTerminate())
        #expect(pad.text == "edit 1")
        #expect(!fixture.pause.isWaiting)
        await fixture.idle()
        #expect(fixture.updates(on: copy).isEmpty)
    }

    /// Opens a file with unsaved edits whose window cancels a quit.
    private func openFileThatCancelsTheQuit(in fixture: MarfaFixture) throws {
        let file = fixture.root.appending(path: "Open.md")
        try "open file".write(to: file, atomically: true, encoding: .utf8)
        fixture.workspace.open(file)
        let window = try #require(fixture.workspace.documents.first { $0.url == file })
        window.text = "open file, unsaved"
        window.resolveUnsavedChanges = { .cancel }
    }

    @Test func theClearingAlertSaysPadPadSendsTheDraftAndBringsItBack() {
        let alert = PadAlert.draftSentToMarfa(clearing: "after 15 minutes")
        #expect(alert.message == "PadPad sends your last draft to Marfa and opens it again if Marfa doesn’t take it.")
        #expect(!alert.message.contains("is in Marfa"))
    }
}

/// Writes a damaged copy carried are sent, or shown again, by what PadPad knows of the instance they were made for.
@MainActor
@Suite struct MarfaSetAsideTests {
    nonisolated static let damaged = MarfaError.storeDamaged(path: "copy.sqlite", reason: "malformed", unsent: 1,
                                                 setAsideStopped: false, message: "")

    /// Queues a create the copy holds blocked for `reason`, as a set-aside carries it.
    static func held(_ reason: BlockedReason, _ text: String) -> @MainActor (FakeCopy) async throws -> Void {
        { fake in
            fake.verdict = { _ in .blocked(reason: reason) }
            _ = try await fake.copy.items.create(Draft(type: "core.note", properties: ["body": .string(text)],
                                                       tags: ["pad"], tier: .feed))
            _ = try await fake.copy.queue.drain()
            fake.verdict = { _ in .accepted }
        }
    }

    /// Marfa's core sends nothing from a set-aside copy until it is filled, so PadPad only opens and fills it.
    @Test(arguments: [true, false])
    func aDamagedCopyIsSetAsideAndFilled(_ keptEverything: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed, openFailures: [Self.damaged], setAside: keptEverything)
        defer { fixture.cleanUp() }
        try await waitUntil("the copy to fill") { fixture.log.all.contains("hydrate") }
        #expect(fixture.log.all == ["open failed", "set aside", "open", "hydrate"])
        #expect(fixture.pad.error == PadMarfaProblem.copySetAside(keptEverything: keptEverything).message)
    }

    /// The set-aside message belongs to every pad that chooses Marfa, so a rename or a format change keeps showing it.
    @Test func aRenameKeepsTheMarfaWideProblem() async throws {
        let fixture = try await MarfaFixture(setup: .feed, openFailures: [Self.damaged])
        defer { fixture.cleanUp() }
        try await waitUntil("the copy to fill") { fixture.log.all.contains("hydrate") }
        let problem = PadMarfaProblem.copySetAside(keptEverything: true).message
        #expect(fixture.pad.error == problem)
        fixture.pad.text = "Trip"
        #expect(fixture.pad.rename(to: "Trip notes"))
        #expect(fixture.pad.error == problem)
    }

    @Test func aFormatChangeKeepsTheMarfaWideProblem() async throws {
        let fixture = try await MarfaFixture(setup: .feed, openFailures: [Self.damaged])
        defer { fixture.cleanUp() }
        try await waitUntil("the copy to fill") { fixture.log.all.contains("hydrate") }
        let problem = PadMarfaProblem.copySetAside(keptEverything: true).message
        #expect(fixture.pad.error == problem)
        fixture.pad.text = "Trip"
        await fixture.pad.changeFormat(to: .txt)
        #expect(fixture.pad.currentFormat == .txt)
        #expect(fixture.pad.error == problem)
    }

    @Test func theSetAsideMessageSaysWhetherEverythingWasKept() {
        #expect(PadMarfaProblem.copySetAside(keptEverything: true).message.hint == "Your unsent changes were kept.")
        #expect(PadMarfaProblem.copySetAside(keptEverything: false).message.hint
            == "Some unsent changes couldn’t be read. The damaged copy is still on this Mac.")
    }

    /// Marfa holds a carried write for another instance only when the copy was filled from an instance other than the
    /// one the write was made for, so its text comes back and the write leaves the queue unsent.
    @Test func writesHeldForAnotherInstanceComeBack() async throws {
        let fixture = try await MarfaFixture(setup: .feed, openFailures: [Self.damaged],
                                             before: Self.held(.instanceChanged, "made for another Marfa"))
        defer { fixture.cleanUp() }
        try await waitUntil("the text to open as a draft") { fixture.recovered.count == 1 }
        await fixture.library.recoveriesFinished()
        #expect(fixture.recovered.first?.text == "made for another Marfa")
        #expect(fixture.recovered.first?.error?.hint == "It was made for a different Marfa. Save it to keep it.")
        #expect(try await fixture.queued().isEmpty)
        #expect(fixture.creates.allSatisfy { $0.verdict == .blocked(reason: .instanceChanged) })
    }

    @Test func writesHeldForAnUnreadRecordComeBack() async throws {
        let fixture = try await MarfaFixture(setup: .feed, openFailures: [Self.damaged],
                                             before: Self.held(.recordUnread, "unread record"))
        defer { fixture.cleanUp() }
        try await waitUntil("the text to open as a draft") { fixture.recovered.count == 1 }
        await fixture.library.recoveriesFinished()
        #expect(fixture.recovered.first?.text == "unread record")
        #expect(try await fixture.queued().isEmpty)
    }

    /// The pad shows its write held for another instance as not taken, and no later hydration, Off and on again or
    /// relaunch sends it.
    @Test(arguments: [false, true])
    func aHeldWriteThePadShowedAsNotTakenIsNeverSentLater(_ offAndOn: Bool) async throws {
        let fixture = try await MarfaFixture(setup: .feed, reopens: true)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        fixture.fake.verdict = { _ in .blocked(reason: .instanceChanged) }
        pad.text = "held for another Marfa"
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        try await fixture.drain()
        try await waitUntil("the pad to stop sending") { pad.marfaLink?.refused == true }
        await fixture.library.recoveriesFinished()
        fixture.fake.verdict = { _ in .accepted }
        if offAndOn {
            fixture.settings.setup = .off
            try await waitUntil("the copy to close") { fixture.library.copy == nil }
            await fixture.library.switching?.value
            await fixture.library.keptWritesDrained()
            fixture.settings.setup = .feed
            await fixture.library.switching?.value
            try await waitUntil("the copy to fill again") { fixture.log.count("hydrate") == 2 }
        } else {
            var hydrated = false
            let forward = fixture.library.onHydrate
            fixture.library.onHydrate = {
                hydrated = true
                forward?()
            }
            fixture.fake.send(Change(origin: .refreshed(.hydrated), itemId: nil, edgeId: nil))
            try await waitUntil("the copy to fill again") { hydrated }
        }
        await fixture.library.recoveriesFinished()
        try await fixture.drain()
        let relaunched = try await MarfaFixture(setup: .feed, relaunching: fixture)
        await relaunched.library.recoveriesFinished()
        try await relaunched.drain()
        #expect(try await relaunched.queued().contains { $0.kind == .createItem } == false)
        #expect(relaunched.creates.allSatisfy { $0.verdict == .blocked(reason: .instanceChanged) })
        #expect(pad.text == "held for another Marfa")
    }

    @Test func theSetAsideMessageStaysWhenTheServerAnswers() async throws {
        let fixture = try await MarfaFixture(setup: .feed, openFailures: [Self.damaged],
                                             fillFailures: [URLError(.notConnectedToInternet)], hydrates: false)
        defer { fixture.cleanUp() }
        try await waitUntil("the fill to fail") { fixture.log.all.contains("hydrate") }
        var heard: [Change] = []
        let forward = fixture.library.onChange
        fixture.library.onChange = { change in
            heard.append(change)
            forward?(change)
        }
        fixture.fake.send(Change(origin: .serverReachable, itemId: nil, edgeId: nil))
        fixture.fake.send(Change(origin: .queueDrained(DrainReport()), itemId: nil, edgeId: nil))
        try await waitUntil("the library to hear the server") { heard.count == 2 }
        #expect(fixture.library.problem == .copySetAside(keptEverything: true))
        // The copy following again tries the fill that failed, so the second fill shows the update was handled.
        fixture.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()), connection: .following))
        try await waitUntil("the fill to be tried again") { fixture.log.count("hydrate") == 2 }
        #expect(fixture.library.problem == .copySetAside(keptEverything: true))
    }
}
