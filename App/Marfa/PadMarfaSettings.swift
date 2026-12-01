import Foundation
import Marfa
import Observation

/// Where pads save, and what Marfa gets: Save to, the place saved notes and drafts go, the server, and the type, tags
/// and properties of every new note. This Mac, the default, keeps today's behavior: nothing leaves the Mac.
@MainActor
@Observable
final class PadMarfaSettings {
    nonisolated static let defaultType = "core.note"

    /// The Save to menu. Reset App and Sign Out return it to This Mac.
    var saveTo: PadSaveDestination {
        didSet {
            defaults.set(saveTo.rawValue, forKey: Keys.saveTo)
            if saveTo != oldValue { onSaveToChange?(oldValue) }
        }
    }
    /// Called with the previous choice each time Save to changes.
    @ObservationIgnored var onSaveToChange: (@MainActor (_ previous: PadSaveDestination) -> Void)?
    /// The Saved menu: where Save puts a note.
    var saved: PadMarfaPlace {
        didSet { defaults.set(saved.rawValue, forKey: Keys.saved) }
    }
    /// The Drafts menu while Save to is Marfa.
    var drafts: PadMarfaDrafts {
        didSet {
            defaults.set(drafts.rawValue, forKey: Keys.drafts)
            if drafts != oldValue { onDraftsChange?() }
        }
    }
    /// Called each time the Drafts choice changes, so a draft that now goes to Marfa sends.
    @ObservationIgnored var onDraftsChange: (@MainActor () -> Void)?
    /// The server's address, kept once a sign-in to it finished.
    var server: String {
        didSet { defaults.set(server, forKey: Keys.server) }
    }
    /// The type of every new note. Set it with `setType(_:)`.
    private(set) var type: String
    /// Tags added to every new note. Set them with `setTags(_:)`.
    private(set) var tags: [String]
    /// Properties set on every new note. The title and body PadPad writes win over these.
    private(set) var properties: JSONObject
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

    private let defaults: UserDefaults

    private enum Keys {
        static let saveTo = "pad.saveDestination"
        static let saved = "pad.marfa.saved"
        static let drafts = "pad.marfa.drafts"
        static let server = "pad.marfa.server"
        static let type = "pad.marfa.type"
        static let tags = "pad.marfa.tags"
        static let properties = "pad.marfa.properties"
        static let settledWrites = "pad.marfa.settledWrites"
        static let all = [saveTo, saved, drafts, server, type, tags, properties, settledWrites]
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        saveTo = defaults.string(forKey: Keys.saveTo).flatMap(PadSaveDestination.init(rawValue:)) ?? .thisMac
        saved = defaults.string(forKey: Keys.saved).flatMap(PadMarfaPlace.init(rawValue:)) ?? .library
        drafts = defaults.string(forKey: Keys.drafts).flatMap(PadMarfaDrafts.init(rawValue:)) ?? .untilCleared
        server = defaults.string(forKey: Keys.server) ?? ""
        let storedType = defaults.string(forKey: Keys.type)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        type = storedType.isEmpty ? Self.defaultType : storedType
        tags = Self.cleaned(defaults.stringArray(forKey: Keys.tags) ?? [])
        properties = defaults.string(forKey: Keys.properties).flatMap { try? JSONObject(json: $0) } ?? [:]
    }

    /// Whether Save to is Marfa.
    var isOn: Bool { saveTo == .marfa }

    /// The tier a quick-pad draft is kept in as it is typed: nil while Save to is This Mac, or drafts stay on this Mac.
    var draftTier: Tier? { isOn ? drafts.place?.tier : nil }

    /// Where Save puts a note, with what every new note gets.
    var savedTarget: PadMarfaTarget { target(in: saved.tier) }

    /// Where a draft is kept as it is typed, with what every new note gets. Nil while drafts stay on this Mac.
    var draftTarget: PadMarfaTarget? { draftTier.map(target(in:)) }

    private func target(in tier: Tier) -> PadMarfaTarget {
        PadMarfaTarget(tier: tier, type: type, tags: tags, properties: properties)
    }

    /// The server as an address PadPad can sign in to, or nil while there is none.
    var serverURL: URL? { Self.address(from: server) }

    /// The address as a person types it: `https://` is added when they leave out the scheme. Nil when it isn't a
    /// server address. Typed with a scheme, any host is an address, such as a machine's name on a private network;
    /// without one, the host needs a dot, a colon or to be `localhost`, so a stray word isn't taken for a server.
    nonisolated static func address(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        let explicit = lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
        guard let url = URL(string: explicit ? trimmed : "https://" + trimmed), let host = url.host(), !host.isEmpty,
              url.user() == nil, url.password() == nil,
              explicit || host.contains(".") || host == "localhost" || host.contains(":") else { return nil }
        return url
    }

    /// The address as shown beside the owner's name: the host, with a port only when it isn't the scheme's own.
    var displayAddress: String {
        guard let url = serverURL, let host = url.host() else { return server }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    func setProperties(_ object: JSONObject) {
        properties = object
        if object.isEmpty { defaults.removeObject(forKey: Keys.properties) }
        else if let json = try? object.json() { defaults.set(json, forKey: Keys.properties) }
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

    /// Tags as a person types them in Settings: separated by commas.
    nonisolated static func tags(from text: String) -> [String] {
        cleaned(text.split(separator: ",").map(String.init))
    }

    /// Forgets what PadPad knew of the copy, once the copy is removed.
    func forgetCopy() {
        settledWrites = []
    }

    /// Restores every Marfa setting. Reset App signs out first.
    func reset() {
        saveTo = .thisMac
        saved = .library
        drafts = .untilCleared
        server = ""
        type = Self.defaultType
        tags = []
        properties = [:]
        forgetCopy()
        for key in Keys.all { defaults.removeObject(forKey: key) }
    }

    private nonisolated static func cleaned(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
