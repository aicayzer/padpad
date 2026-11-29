import AppKit
import Foundation
import Testing
@testable import Pad

/// Waits until `condition` holds and returns as soon as it does, so a slow or busy machine only makes a test wait
/// longer, never fail. If the condition has not held when `timeout` passes, the test fails with `step` and
/// whatever `diagnostics` reports, and the call throws so the test stops there.
///
/// Wait for something that happens, never for time to pass. To prove something did not happen, first wait for a
/// signal that the work which could have caused it has finished, then assert the absence.
@MainActor
func waitUntil(
    _ step: String,
    timeout: Duration = .seconds(15),
    diagnostics: @MainActor () -> String = { "" },
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @MainActor () async throws -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while !(try await condition()) {
        if ContinuousClock.now >= deadline {
            let detail = diagnostics()
            let message = detail.isEmpty ? "Timed out waiting for \(step)" : "Timed out waiting for \(step)\n\(detail)"
            try #require(try await condition(), Comment(rawValue: message), sourceLocation: sourceLocation)
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Returns after the main run loop has gone idle `turns` times, which means everything queued before the call, such
/// as a SwiftUI update, a layout pass or a Core Animation commit, has run. Callers use it where a test has to let
/// AppKit and SwiftUI catch up with a change and no property reports that they have.
@MainActor
func settleRunLoop(turns: Int = 2) async {
    for _ in 0..<turns {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let observer = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, false, Int.max
            ) { observer, _ in
                CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
                continuation.resume()
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }
}

extension PadMarkdownEditorController {
    /// Returns once the app has handled every message the page posted before this call. The page's replies and its
    /// posted messages reach the app in the order the page sent them, so a script reply is the last of them. A
    /// test uses it to prove nothing is still on its way before it asserts that nothing happened.
    func finishPendingPageMessages() async throws {
        _ = try await webView.evaluateJavaScript("true")
    }
}
