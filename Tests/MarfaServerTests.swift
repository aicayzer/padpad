import Foundation
import Marfa
import Testing
@testable import Pad

/// The quick pad against a real Marfa server, through the real working copy. It runs only where the environment
/// names a test server and an API key; it writes items there and deletes them at the end.
@MainActor
@Suite(.enabled(if: MarfaServer.address != nil, "set MARFA_API_URL and MARFA_API_KEY to run against a test Marfa"))
struct MarfaServerTests {
    @Test func aPadReachesTheServerAndWaitsOutAnOutage() async throws {
        let address = try #require(MarfaServer.address)
        let key = try #require(MarfaServer.key)
        let good = try Server(url: address, key: key)
        let unreachable = try Server(url: URL(string: "http://127.0.0.1:9")!, key: key)
        let run = UUID().uuidString.prefix(8).lowercased()
        let suite = "pad-marfa-server-\(run)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.setLifecyclePreferences(saveAutomatically: false)
        let settings = PadMarfaSettings(defaults: defaults)
        settings.server = address.absoluteString
        settings.destination = .feed
        settings.setTag("pad-test-\(run)")
        let signIns = ScriptedSignIns(server: good)
        let library = PadMarfaLibrary(settings: settings, signIns: signIns, store: root.appending(path: "copy.sqlite"),
                                      drainer: { _ in })
        let workspace = PadWorkspace(settings: AppSettings(defaults: defaults), defaults: defaults,
                                     presentsWindows: false, defaultFolder: root, presentAlert: AlertRecorder().present,
                                     marfa: library)
        let pad = workspace.quickPad
        let pause = ManualPause()
        pad.marfaPause = pause

        func send(_ text: String) async {
            pad.text = text
            pause.fire()
            _ = await pad.marfaSending?.value
        }

        library.start()
        var copy = try #require(await library.workingCopy())
        try await until { library.hasHydrated }

        // 1. The first text creates the item in the feed.
        await send("PadPad server test \(run)\n\nfirst")
        let id = try #require(pad.marfaLink?.itemID)
        _ = try await copy.queue.drain()
        var item = try #require(try await MarfaServer.read(id, from: good, in: root))
        #expect(item.tier == .feed)
        #expect(item.title == "PadPad server test \(run)")
        #expect(item.tags.contains("pad-test-\(run)"))

        // 2. A pause in typing updates it.
        await send("PadPad server test \(run)\n\nfirst, second")
        _ = try await copy.queue.drain()

        // 3. Save moves it to the library.
        await pad.saveToMarfa()
        #expect(pad.notice == "Saved to Marfa")
        _ = try await copy.queue.drain()

        // 4. The server holds the pad as PadPad last sent it.
        item = try #require(try await MarfaServer.read(id, from: good, in: root))
        #expect(item.tier == .library)
        #expect(item.body == "PadPad server test \(run)\n\nfirst, second")
        #expect(try await library.pads().map(\.id) == [id])

        // 5. With the server out of reach, writes wait in the queue, and nothing is said about it.
        signIns.use(unreachable)
        try await library.startCodeSignIn().finish()
        copy = try #require(await library.workingCopy())
        await send("PadPad server test \(run)\n\nfirst, second, offline")
        #expect(!pad.isDirty)
        _ = try? await copy.queue.drain()
        let waiting = try await copy.queue.all().filter { $0.itemId == id && $0.verdict == nil }
        #expect(waiting.count == 1)
        #expect(pad.error == nil)
        var asked: [Int] = []
        #expect(await library.signOut { pads in
            asked.append(pads)
            return false
        } == .kept)
        #expect(asked == [1])

        // The server answers again, and the queue drains.
        signIns.use(good)
        try await library.startCodeSignIn().finish()
        copy = try #require(await library.workingCopy())
        _ = try await copy.queue.drain()
        #expect(try await copy.queue.all().filter { $0.itemId == id && $0.verdict == nil }.isEmpty)
        item = try #require(try await MarfaServer.read(id, from: good, in: root))
        #expect(item.body == "PadPad server test \(run)\n\nfirst, second, offline")
        #expect(item.tier == .library)

        _ = try await copy.items.delete(id)
        _ = try await copy.queue.drain()
        #expect(await library.signOut { _ in true } == .signedOut)
    }
}

enum MarfaServer {
    static var address: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard let text = environment["MARFA_API_URL"], environment["MARFA_API_KEY"]?.isEmpty == false else { return nil }
        return URL(string: text)
    }

    static var key: String? { ProcessInfo.processInfo.environment["MARFA_API_KEY"] }

    /// Reads an item as the server holds it, through a copy of its own that shares nothing with PadPad's.
    static func read(_ id: String, from server: Server, in root: URL) async throws -> Item? {
        let store = root.appending(path: "read-\(UUID().uuidString).sqlite")
        let copy = try await WorkingCopy.open(store: store, server: server)
        _ = try await copy.hydrate(types: ["core.note"], tier: .all)
        let item = try await copy.items.get(id)
        await copy.close()
        return item
    }
}

/// Waits for something the network decides, checking every 50 milliseconds for up to 30 seconds.
@MainActor
func until(_ condition: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while ContinuousClock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(50))
    }
    Issue.record("the condition never held", sourceLocation: sourceLocation)
}
