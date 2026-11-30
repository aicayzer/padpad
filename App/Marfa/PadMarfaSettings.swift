import Foundation
import Marfa
import Observation

/// Where the quick pad keeps its pads. Off keeps today's behavior: nothing leaves the Mac until it is saved as a file.
enum PadMarfaDestination: String, CaseIterable, Identifiable {
    case off, feed, library

    var id: String { rawValue }

    /// The tier a new pad is created in.
    var tier: Tier? {
        switch self {
        case .off: nil
        case .feed: .feed
        case .library: .library
        }
    }
}

/// The Marfa settings: the destination, the server, and what every new pad's item gets.
@MainActor
@Observable
final class PadMarfaSettings {
    nonisolated static let defaultType = "core.note"
    nonisolated static let defaultTag = "pad"

    var destination: PadMarfaDestination {
        didSet {
            defaults.set(destination.rawValue, forKey: Keys.destination)
            if destination != oldValue { onDestinationChange?(oldValue) }
        }
    }
    /// Called with the previous destination each time the destination changes.
    @ObservationIgnored var onDestinationChange: (@MainActor (_ previous: PadMarfaDestination) -> Void)?
    /// The server's address as the person typed it.
    var server: String {
        didSet { defaults.set(server, forKey: Keys.server) }
    }
    /// The type of every new pad's item. Set it with `setType(_:)`.
    private(set) var type: String
    /// Tags added to every new pad's item, beside PadPad's tag. Set them with `setTags(_:)`.
    private(set) var tags: [String]
    /// Properties set on every new pad's item. PadPad's own title and body win over these.
    private(set) var properties: JSONObject
    /// The instance the copy was last hydrated from. A copy set aside without saying its instance holds writes made for
    /// this one.
    var lastInstance: String? {
        didSet { defaults.set(lastInstance, forKey: Keys.lastInstance) }
    }
    /// The copy was once hydrated from another instance than before, so its queue may hold writes made for an earlier
    /// one, or PadPad showed writes held for another instance as not taken. Either way, no such write is sent.
    var instanceChanged: Bool {
        didSet { defaults.set(instanceChanged, forKey: Keys.instanceChanged) }
    }
    /// Writes whose text PadPad shows elsewhere: in a file, a draft or a pad that keeps it. They leave the queue once
    /// Marfa stops trying them, and are never shown again. Read and written straight from the defaults, so a write
    /// settled just before quitting is known at the next launch.
    var settledWrites: Set<String> {
        get { Set(defaults.stringArray(forKey: Keys.settledWrites) ?? []) }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: Keys.settledWrites) }
            else { defaults.set(newValue.sorted(), forKey: Keys.settledWrites) }
        }
    }
    /// The tag that marks an item as one of PadPad's pads. PadPad lists and reopens only items that carry it, adds it
    /// to every pad it creates, and never removes it. Changing it affects new pads and listings, not existing items.
    /// It is never empty. Set it with `setTag(_:)`.
    private(set) var tag: String

    private let defaults: UserDefaults

    private enum Keys {
        static let destination = "pad.marfa.destination"
        static let server = "pad.marfa.server"
        static let type = "pad.marfa.type"
        static let tags = "pad.marfa.tags"
        static let properties = "pad.marfa.properties"
        static let tag = "pad.marfa.tag"
        static let lastInstance = "pad.marfa.lastInstance"
        static let instanceChanged = "pad.marfa.instanceChanged"
        static let settledWrites = "pad.marfa.settledWrites"
        static let all = [destination, server, type, tags, properties, tag, lastInstance, instanceChanged, settledWrites]
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        destination = defaults.string(forKey: Keys.destination).flatMap(PadMarfaDestination.init(rawValue:)) ?? .off
        server = defaults.string(forKey: Keys.server) ?? ""
        let storedType = defaults.string(forKey: Keys.type)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        type = storedType.isEmpty ? Self.defaultType : storedType
        tags = Self.cleaned(defaults.stringArray(forKey: Keys.tags) ?? [])
        properties = defaults.string(forKey: Keys.properties).flatMap { try? JSONObject(json: $0) } ?? [:]
        let storedTag = defaults.string(forKey: Keys.tag)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        tag = storedTag.isEmpty ? Self.defaultTag : storedTag
        lastInstance = defaults.string(forKey: Keys.lastInstance)
        instanceChanged = defaults.bool(forKey: Keys.instanceChanged)
    }

    /// The server as an address PadPad can sign in to, or nil while there is none.
    var serverURL: URL? {
        let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil, url.host() != nil else { return nil }
        return url
    }

    /// Sets the default properties from a JSON object's text. Text that is not a JSON object changes nothing and throws.
    func setProperties(json: String) throws {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        let object = trimmed.isEmpty ? [:] : try JSONObject(json: trimmed)
        properties = object
        if object.isEmpty { defaults.removeObject(forKey: Keys.properties) }
        else { defaults.set(try object.json(), forKey: Keys.properties) }
    }

    func setType(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        type = trimmed.isEmpty ? Self.defaultType : trimmed
        defaults.set(type, forKey: Keys.type)
    }

    func setTags(_ value: [String]) {
        tags = Self.cleaned(value)
        defaults.set(tags, forKey: Keys.tags)
    }

    /// An empty tag restores the default, so PadPad always has a tag to list its pads by.
    func setTag(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        tag = trimmed.isEmpty ? Self.defaultTag : trimmed
        defaults.set(tag, forKey: Keys.tag)
    }

    /// The tags a new pad's item is created with: PadPad's tag first, then the default tags, each once.
    var createTags: [String] { Self.cleaned([tag] + tags) }

    /// Forgets what PadPad knew of the copy, once the copy is removed.
    func forgetCopy() {
        lastInstance = nil
        instanceChanged = false
        settledWrites = []
    }

    /// Restores every Marfa setting. Reset App signs out first.
    func reset() {
        destination = .off
        server = ""
        type = Self.defaultType
        tags = []
        properties = [:]
        tag = Self.defaultTag
        forgetCopy()
        for key in Keys.all { defaults.removeObject(forKey: key) }
    }

    private static func cleaned(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
