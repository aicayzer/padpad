import Foundation
import Marfa

/// Where saved pads go: the Save to menu in Files settings. This Mac keeps today's behavior: nothing leaves the Mac.
enum PadSaveDestination: String, CaseIterable, Identifiable {
    case thisMac, marfa

    var id: String { rawValue }
    var title: String {
        switch self {
        case .thisMac: "This Mac"
        case .marfa: "Marfa"
        }
    }

    /// Whether a rich text pad is converted on its way to this destination, which Editor settings then say.
    var convertsRichText: Bool { self == .marfa }
}

/// What happens to a quick-pad draft that has not been saved, while Save to is This Mac.
enum PadDraftKeeping: String, CaseIterable, Identifiable {
    case untilCleared, folder

    var id: String { rawValue }
    var title: String {
        switch self {
        case .untilCleared: "Keep until cleared"
        case .folder: "Folder"
        }
    }
}

/// The place in Marfa a note is kept in.
enum PadMarfaPlace: String, CaseIterable, Identifiable {
    case library, feed

    var id: String { rawValue }
    var title: String {
        switch self {
        case .library: "Library"
        case .feed: "Feed"
        }
    }
    var tier: Tier {
        switch self {
        case .library: .library
        case .feed: .feed
        }
    }
}

/// What happens to a quick-pad draft that has not been saved, while Save to is Marfa: it stays on this Mac until it
/// clears, or it is kept in Marfa as it is typed.
enum PadMarfaDrafts: String, CaseIterable, Identifiable {
    case untilCleared, feed, library

    var id: String { rawValue }
    var title: String {
        switch self {
        case .untilCleared: "Keep until cleared"
        case .feed: "Feed"
        case .library: "Library"
        }
    }
    /// The place a draft is kept in as it is typed, or nil while drafts stay on this Mac.
    var place: PadMarfaPlace? {
        switch self {
        case .untilCleared: nil
        case .feed: .feed
        case .library: .library
        }
    }
}

/// Where and how one save goes to Marfa: the place, the type, and the tags and properties a new note gets. Settings
/// give the default for saved notes and for drafts; a later per-save choice replaces it for one save.
struct PadMarfaTarget: Equatable {
    var tier: Tier
    var type: String
    var tags: [String]
    var properties: JSONObject
}
