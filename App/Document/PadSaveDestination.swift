import Foundation

/// Where saved pads go. Files settings offers each case in the Save to menu.
enum PadSaveDestination: String, CaseIterable, Identifiable {
    case thisMac

    var id: String { rawValue }
    var title: String {
        switch self {
        case .thisMac: "This Mac"
        }
    }

    /// Whether a rich text pad is converted on its way to this destination, which Editor settings then say.
    var convertsRichText: Bool {
        switch self {
        case .thisMac: false
        }
    }
}

/// What happens to a quick-pad draft that has not been saved.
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
