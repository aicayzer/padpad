import AppKit
import Foundation
import Synchronization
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

/// The preferences suites this test process made. A suite's preferences file is written by the system's preferences
/// daemon, which can write it again after the suite was removed, so the files are removed once more as the process
/// ends.
enum PadTestSuites {
    private static let names = Mutex<Set<String>>([])
    private static let sweepAtExit: Void = {
        atexit {
            let suites = PadTestSuites.names.withLock { $0 }
            for suite in suites {
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
                CFPreferencesSynchronize(suite as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            }
            usleep(300_000)
            for suite in suites { try? FileManager.default.removeItem(at: PadTestSuites.file(of: suite)) }
        }
    }()

    static func track(_ suite: String) {
        _ = sweepAtExit
        names.withLock { _ = $0.insert(suite) }
    }

    static func file(of suite: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences/\(suite).plist")
    }
}

extension UserDefaults {
    /// A defaults suite for a test, whose preferences file is removed when the test process ends.
    static func tracked(suiteName suite: String) -> UserDefaults? {
        PadTestSuites.track(suite)
        return UserDefaults(suiteName: suite)
    }

    /// Removes a test suite's values and its preferences file.
    func discardDomain(_ suite: String) {
        removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: PadTestSuites.file(of: suite))
    }
}
