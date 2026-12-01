import AppKit
import KeyboardShortcuts
import SwiftUI

struct EditingShortcutSettings: View {
    let shortcuts: EditingShortcuts
    var actions: [EditingAction] = EditingAction.allCases

    var body: some View {
        ForEach(actions) { action in
            let shortcut = shortcuts.shortcut(for: action)
            ShortcutRow(title: action.title, identifier: action.rawValue,
                        shortcut: shortcut, defaultShortcut: action.defaultShortcut,
                        restore: { shortcuts.restoreDefault(for: action) }) {
                ShortcutRecorder(source: .value(shortcut, { shortcuts.set($0, for: action) }),
                                 validate: { shortcuts.validate($0, for: action) })
                    .accessibilityIdentifier("editingShortcut.\(action.rawValue)")
            }
        }
    }
}

struct GlobalShortcutSetting: View {
    let shortcuts: EditingShortcuts
    @State private var shortcut = KeyboardShortcuts.getShortcut(for: .pad)

    var body: some View {
        ShortcutRow(title: "Show or hide \(Bundle.main.displayName)", identifier: "global",
                    shortcut: shortcut, defaultShortcut: KeyboardShortcuts.Name.pad.initialShortcut,
                    restore: { KeyboardShortcuts.reset(.pad) }) {
            ShortcutRecorder(source: .name(.pad), validate: { shortcuts.validateGlobal($0) })
                .accessibilityIdentifier("globalShortcut")
        }
        .onAppear { shortcut = KeyboardShortcuts.getShortcut(for: .pad) }
        // The package keeps this shortcut in preferences and publishes no other public change notice.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in
                shortcut = KeyboardShortcuts.getShortcut(for: .pad)
            }
    }
}

/// One shortcut's settings row. While the shortcut is empty and has a default, an arrow sits where
/// the recorder's clear button does and restores it.
private struct ShortcutRow<Recorder: View>: View {
    let title: String
    let identifier: String
    let shortcut: KeyboardShortcuts.Shortcut?
    let defaultShortcut: KeyboardShortcuts.Shortcut?
    let restore: () -> Void
    @ViewBuilder let recorder: Recorder

    var body: some View {
        LabeledContent(title) {
            recorder
                .overlay(alignment: .trailing) {
                    if shortcut == nil, defaultShortcut != nil { restoreButton }
                }
        }
    }

    private var restoreButton: some View {
        Button {
            // Clearing leaves the recorder listening. Stop it, so the next key can't replace the default.
            NSApp.keyWindow?.makeFirstResponder(nil)
            restore()
        } label: {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.default)
        .padding(.trailing, 2)
        .help("Restore the default shortcut")
        .accessibilityLabel("Restore default shortcut for \(title)")
        .accessibilityIdentifier("restoreShortcut.\(identifier)")
    }
}

/// The package's AppKit recorder at PadPad's width. Its SwiftUI view stays 130 points wide, too
/// narrow for the centered prompt to clear the trailing control.
private struct ShortcutRecorder: NSViewRepresentable {
    enum Source {
        /// A global shortcut, which the package stores and registers.
        case name(KeyboardShortcuts.Name)
        /// A shortcut PadPad stores.
        case value(KeyboardShortcuts.Shortcut?, (KeyboardShortcuts.Shortcut?) -> Void)
    }

    let source: Source
    let validate: (KeyboardShortcuts.Shortcut) -> KeyboardShortcuts.ValidationResult

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> KeyboardShortcuts.RecorderCocoa {
        let recorder: KeyboardShortcuts.RecorderCocoa = switch source {
        case .name(let name): .init(for: name)
        case .value(let shortcut, let change): .init(shortcut: shortcut, onChange: change)
        }
        recorder.target = context.coordinator
        recorder.action = #selector(Coordinator.recorderSentAction)
        return recorder
    }

    func updateNSView(_ recorder: KeyboardShortcuts.RecorderCocoa, context: Context) {
        recorder.validateShortcut = validate
        context.coordinator.change = nil
        if case .value(let shortcut, let change) = source {
            recorder.shortcut = shortcut
            context.coordinator.change = change
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: KeyboardShortcuts.RecorderCocoa,
                      context: Context) -> CGSize? {
        CGSize(width: 156, height: nsView.intrinsicContentSize.height)
    }

    @MainActor final class Coordinator: NSObject {
        var change: ((KeyboardShortcuts.Shortcut?) -> Void)?

        /// The package misses a click on the clear button while another recorder is listening: the field
        /// empties and the shortcut stays. The search field still sends its action, so clear it here.
        @objc func recorderSentAction(_ recorder: KeyboardShortcuts.RecorderCocoa) {
            guard recorder.stringValue.isEmpty, recorder.shortcut != nil else { return }
            recorder.shortcut = nil
            change?(nil)
        }
    }
}
