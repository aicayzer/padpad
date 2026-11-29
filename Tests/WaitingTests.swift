import Foundation
import Testing
@testable import Pad

@MainActor
@Suite struct WaitingTests {
    @Test func returnsAtOnceWhenTheConditionAlreadyHolds() async throws {
        let start = ContinuousClock.now
        try await waitUntil("a condition that holds", timeout: .seconds(30)) { true }
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func returnsAsSoonAsTheConditionStartsToHold() async throws {
        var ready = false
        let task = Task { @MainActor in
            await settleRunLoop()
            ready = true
        }
        try await waitUntil("a flag set from another task", timeout: .seconds(30)) { ready }
        await task.value
        #expect(ready)
    }

    @Test func failsWhenTheConditionNeverHolds() async {
        await withKnownIssue("A wait that times out is a failure") {
            try await waitUntil("a condition that never holds", timeout: .milliseconds(50)) { false }
        }
    }

    @Test func runsTheDiagnosticsOnlyWhenTheWaitTimesOut() async throws {
        var reported = 0
        try await waitUntil("a condition that holds", diagnostics: { reported += 1; return "state" }) { true }
        #expect(reported == 0)
    }

    @Test func settlingTheRunLoopRunsWorkQueuedBeforeIt() async {
        var ran = false
        DispatchQueue.main.async { ran = true }
        await settleRunLoop()
        #expect(ran)
    }
}
