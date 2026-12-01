import SwiftUI

/// The quick pad's History button: recent pads under Today, Yesterday and their dates, each with its time, and a
/// last item for finding any other file or, while Save to is Marfa, any other note.
struct PadHistoryMenu: View {
    let items: [PadHistoryItem]
    /// The last item's title.
    let openTitle: String
    /// The last item's keyboard shortcut, as the menu bar has it.
    var openShortcut: KeyboardShortcut?
    let open: () -> Void

    var body: some View {
        Menu {
            ForEach(PadHistory.groups(of: items)) { group in
                Section(group.title) {
                    ForEach(group.items) { item in
                        // A toggle draws the tick beside the pad the quick pad shows now.
                        Toggle(isOn: Binding(get: { item.isCurrent }, set: { _ in item.open() })) {
                            Text("\(Text(PadHistory.time(of: item.date)).monospacedDigit())  \(item.name)")
                        }
                    }
                }
            }
            if !items.isEmpty { Divider() }
            Button(openTitle, action: open)
                .keyboardShortcut(openShortcut)
        } label: {
            Image(systemName: "clock.arrow.circlepath").frame(width: 16)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(PadToolbarButtonStyle())
        .accessibilityLabel("History")
        .accessibilityIdentifier("historyMenu")
        .help("History")
    }
}
