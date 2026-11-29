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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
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
        let first = try await MarfaFixture(destination: .feed)
        defer { first.cleanUp() }
        first.fake.verdict = { _ in nil }
        first.pad.text = "typed before quitting"
        first.pause.fire()
        _ = await first.pad.marfaSending?.value
        #expect(await first.workspace.prepareToTerminate())
        let second = try await MarfaFixture(destination: .feed, relaunching: first)
        #expect(second.pad.text.isEmpty)
        second.fake.verdict = { _ in verdict }
        try await second.drain()
        try await waitUntil("the text to open as a draft") { second.recovered.count == 1 }
        #expect(second.recovered.first?.text == "typed before quitting")
        await second.library.recoveriesFinished()
        let third = try await MarfaFixture(destination: .feed, relaunching: second)
        await third.library.recoveriesFinished()
        #expect(third.recovered.isEmpty)
    }

    @Test func aDeadWriteOnAnEarlierPadComesBackWithoutTouchingTheQuickPad() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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
        let fixture = try await MarfaFixture(destination: .feed)
        defer { fixture.cleanUp() }
        let pad = fixture.pad
        let id = try await fixture.createSent("# Plan\n\nbody")
        pad.text = "# Plan B\n\nbody"
        try await renameElsewhere(id, to: "Trip", in: fixture)
        _ = await pad.reconcileWithMarfa()?.value
        #expect(pad.text == "# Plan B\n\nbody")
        fixture.pause.fire()
        _ = await pad.marfaSending?.value
        let update = try #require(fixture.updates(on: id).last)
        #expect(update.baseVersion == 1)
        #expect(update.body["properties"]?.object?["title"]?.string == "Plan B")
    }

    @Test func aCleanPadTakesATitleRenamedElsewhere() async throws {
        let fixture = try await MarfaFixture(destination: .feed)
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

    @Test(arguments: [true, false])
    func aDamagedCopyIsSetAsideAndHydratedBeforeItSends(_ keptEverything: Bool) async throws {
        let fixture = try await MarfaFixture(destination: .feed, openFailures: [Self.damaged], setAside: keptEverything)
        defer { fixture.cleanUp() }
        try await waitUntil("the carried writes to drain") { fixture.log.all.contains("drain") }
        #expect(fixture.log.all == ["open failed", "set aside", "open", "hydrate", "drain"])
        #expect(fixture.pad.error == PadMarfaProblem.copySetAside(keptEverything: keptEverything).message)
    }

    @Test func theSetAsideMessageSaysWhetherEverythingWasKept() {
        #expect(PadMarfaProblem.copySetAside(keptEverything: true).message.hint == "Your unsent changes were kept.")
        #expect(PadMarfaProblem.copySetAside(keptEverything: false).message.hint
            == "Some unsent changes couldn’t be read. The damaged copy is still on this Mac.")
    }

    @Test func writesHeldForAnotherInstanceAreSentWhenTheInstanceIsTheRecordedOne() async throws {
        let fixture = try await MarfaFixture(destination: .feed, openFailures: [Self.damaged],
                                             recordedInstance: "instance-1",
                                             before: Self.held(.instanceChanged, "carried"))
        defer { fixture.cleanUp() }
        try await waitUntil("the carried writes to drain") { fixture.log.all.contains("drain") }
        #expect(fixture.log.all == ["open failed", "set aside", "open", "hydrate", "release", "drain"])
        await fixture.library.recoveriesFinished()
        #expect(fixture.recovered.isEmpty)
        #expect(fixture.library.problem == .copySetAside(keptEverything: true))
        #expect(fixture.settings.lastInstance == "instance-1")
    }

    @Test(arguments: [(nil, false), ("instance-0", false), ("instance-1", true)] as [(String?, Bool)])
    func writesHeldForAnotherInstanceComeBackWhenTheInstanceDiffers(_ recorded: String?, _ changed: Bool) async throws {
        let fixture = try await MarfaFixture(destination: .feed, openFailures: [Self.damaged],
                                             recordedInstance: recorded, instanceChanged: changed,
                                             before: Self.held(.instanceChanged, "made for another Marfa"))
        defer { fixture.cleanUp() }
        try await waitUntil("the text to open as a draft") { fixture.recovered.count == 1 }
        #expect(fixture.recovered.first?.text == "made for another Marfa")
        #expect(fixture.recovered.first?.error?.hint == "It was made for a different Marfa. Save it to keep it.")
        #expect(fixture.log.count("release") == 0)
    }

    @Test func writesHeldForAnUnreadRecordComeBack() async throws {
        let fixture = try await MarfaFixture(destination: .feed, openFailures: [Self.damaged],
                                             recordedInstance: "instance-1",
                                             before: Self.held(.recordUnread, "unread record"))
        defer { fixture.cleanUp() }
        try await waitUntil("the text to open as a draft") { fixture.recovered.count == 1 }
        #expect(fixture.recovered.first?.text == "unread record")
        #expect(fixture.log.count("release") == 0)
    }

    @Test func writesHeldForAnotherInstanceAreSentAfterAFailedHydrationAndARelaunch() async throws {
        let signedOut = MarfaError.signedOut(origin: "https://marfa.example.com", message: "")
        let first = try await MarfaFixture(destination: .feed, openFailures: [Self.damaged], hydrateFailures: [signedOut],
                                           recordedInstance: "instance-1",
                                           before: Self.held(.instanceChanged, "carried"), hydrates: false)
        defer { first.cleanUp() }
        try await waitUntil("the hydration to fail") { first.log.all.contains("hydrate failed") }
        await first.library.recoveriesFinished()
        #expect(first.log.count("release") == 0)
        #expect(first.recovered.isEmpty)
        let second = try await MarfaFixture(destination: .feed, relaunching: first)
        // The new launch drains when the copy opens and again once the hydration released the held writes.
        try await waitUntil("the released writes to drain") { second.log.all.drop { $0 != "release" }.contains("drain") }
        #expect(second.log.count("release") == 1)
        #expect(second.log.all.firstIndex(of: "hydrate").map { $0 < second.log.all.firstIndex(of: "release")! } == true)
        await second.library.recoveriesFinished()
        #expect(second.recovered.isEmpty)
    }

    @Test func theSetAsideMessageStaysWhenTheServerAnswers() async throws {
        let fixture = try await MarfaFixture(destination: .feed, openFailures: [Self.damaged])
        defer { fixture.cleanUp() }
        try await waitUntil("the carried writes to drain") { fixture.log.all.contains("drain") }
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
        // An update asking for a hydration comes after the one saying the copy follows, so the hydration shows both
        // were handled.
        fixture.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()), connection: .following))
        fixture.fake.sendUpdate(CopyUpdate(reread: .parts(Reread.Parts()), connection: .needsHydration(nil)))
        try await waitUntil("the copy to hydrate again") { fixture.log.count("hydrate") == 2 }
        #expect(fixture.library.problem == .copySetAside(keptEverything: true))
    }
}
