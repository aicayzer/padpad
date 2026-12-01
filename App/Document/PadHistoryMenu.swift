import AppKit
import SwiftUI

/// The quick pad's History button. It shows and hides `PadHistoryList` inside the window.
struct PadHistoryButton: View {
    @Binding var isShown: Bool

    var body: some View {
        Button { isShown.toggle() } label: {
            Image(systemName: "clock.arrow.circlepath").frame(width: 16)
        }
        .buttonStyle(PadToolbarButtonStyle())
        .accessibilityLabel("History")
        .accessibilityValue(isShown ? "Shown" : "")
        .accessibilityIdentifier("historyMenu")
        .help("History")
    }
}

/// Recent pads under their day's heading (Today, Yesterday, then the date), the current one ticked, and a last item
/// for finding any other file or, while Save to is Marfa, any other note. It sits inside the window under the toolbar
/// and closes on a choice, a click outside it, Escape, or the window losing focus.
struct PadHistoryList: View {
    let items: [PadHistoryItem]
    let openTitle: String
    /// The last item's keyboard shortcut as the menu bar shows it, such as ⇧⌘O.
    var openShortcut: String?
    /// The tallest the list may grow before it scrolls.
    let maxHeight: CGFloat
    let open: () -> Void
    let close: () -> Void
    @State private var contentHeight: CGFloat = 0
    private static let lastItemHeight: CGFloat = 34
    @State private var escape: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(PadHistory.groups(of: items)) { group in
                        Text(group.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.items) { item in
                            PadHistoryRow(title: item.name, isCurrent: item.isCurrent) {
                                close()
                                if !item.isCurrent { item.open() }
                            }
                            .contextMenu {
                                if let trash = item.trash {
                                    Button("Move to Trash") {
                                        close()
                                        trash()
                                    }
                                }
                            }
                        }
                    }
                }
                .padding([.horizontal, .top], 5)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            // The last item stays in view below the list however long it grows.
            .frame(height: items.isEmpty ? 0 : min(contentHeight, max(0, maxHeight - Self.lastItemHeight)))
            PadHistoryRow(title: openTitle, detail: openShortcut) {
                close()
                open()
            }
            .padding(5)
            .frame(height: Self.lastItemHeight)
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("History")
        .accessibilityIdentifier("historyList")
        .onAppear {
            // Escape closes the list before the window's own Escape, which would hide the quick pad.
            escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53 else { return event }
                close()
                return nil
            }
        }
        .onDisappear {
            if let escape { NSEvent.removeMonitor(escape) }
            escape = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in close() }
    }
}

private struct PadHistoryRow: View {
    let title: String
    var detail: String?
    var isCurrent = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 14)
                    .opacity(isCurrent ? 1 : 0)
                    .accessibilityHidden(true)
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).foregroundStyle(hovered ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(hovered ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
