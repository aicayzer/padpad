import AppKit
import SwiftUI

/// Signing in to a Marfa: the address, then the server's own page in a browser, or a code typed on another device.
/// The same steps and words as Little Memos' sheet.
struct PadMarfaSignInSheet: View {
    /// What the tick beside the address says about what is typed.
    private enum Check: Equatable {
        case checking, found, unanswered
    }

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var check: (address: String, result: Check)?
    @State private var working = false
    @State private var codeSignIn: PadCodeSignIn?
    @State private var error: String?
    @State private var signing: Task<Void, Never>?
    private let library: PadMarfaLibrary

    init(library: PadMarfaLibrary) {
        self.library = library
        _text = State(initialValue: library.settings.server)
    }

    private var server: URL? { PadMarfaSettings.address(from: text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sign In to Marfa").font(.headline)
                if codeSignIn == nil {
                    Text("Next, you sign in on its own page.").foregroundStyle(.secondary)
                } else {
                    Text("Approve this app with the code on another page.").foregroundStyle(.secondary)
                }
            }
            if let codeSignIn {
                codeContent(codeSignIn)
            } else {
                addressField
            }
            if let error {
                Text(error).foregroundStyle(Color("ErrorColor")).textSelection(.enabled)
            }
            HStack {
                if codeSignIn == nil {
                    Button("Sign In with a Code…") { begin(withCode: true) }
                        .disabled(working || server == nil)
                        .accessibilityIdentifier("marfaSignInWithCode")
                }
                Spacer()
                if working && codeSignIn == nil { ProgressView().controlSize(.small) }
                Button("Cancel") { signing?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(working && codeSignIn == nil)
                if codeSignIn == nil {
                    Button("Continue") { begin(withCode: false) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(working || server == nil)
                        .accessibilityIdentifier("marfaSignInContinue")
                }
            }
        }
        .padding(22)
        .frame(width: 400)
        .interactiveDismissDisabled(working)
        .task(id: working ? nil : text) { [address = working ? nil : text] in
            if let address { await checkAddress(address) }
        }
    }

    private var addressField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Address").font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField("Address", text: $text, prompt: Text("marfa.example"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .disabled(working)
                    .onSubmit { begin(withCode: false) }
                    .accessibilityIdentifier("marfaAddress")
                tick
            }
        }
    }

    private var tick: some View {
        Group {
            if let check, check.address == text {
                switch check.result {
                case .checking:
                    ProgressView().controlSize(.mini)
                case .found:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        .accessibilityLabel("Marfa answers at this address")
                case .unanswered:
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                        .help("Marfa isn’t answering at this address.")
                        .accessibilityLabel("Marfa isn’t answering at this address")
                }
            } else {
                Color.clear
            }
        }
        .frame(width: 16, height: 16)
    }

    private func codeContent(_ sign: PadCodeSignIn) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(sign.code).font(.title.monospaced()).textSelection(.enabled)
            Link("Open \(sign.address.host() ?? "Marfa") to Enter the Code",
                 destination: sign.completeAddress ?? sign.address)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for you to approve the sign-in…").foregroundStyle(.secondary)
            }
        }
    }

    private func checkAddress(_ address: String) async {
        guard let url = PadMarfaSettings.address(from: address) else { check = nil; return }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        check = (address, .checking)
        let answered = await library.answers(at: url)
        guard !Task.isCancelled else { return }
        check = (address, answered ? .found : .unanswered)
    }

    /// Signs in, or goes straight on when a sign-in that writes the notes' type is already kept. Finishing chooses
    /// Marfa in Save to.
    private func begin(withCode: Bool) {
        guard let url = server, !working else { return }
        working = true
        error = nil
        signing = Task { @MainActor in
            defer {
                working = false
                codeSignIn = nil
            }
            do {
                if withCode {
                    if let sign = try await library.startCodeSignIn(to: url) {
                        codeSignIn = sign
                        _ = try await sign.finish()
                    }
                } else {
                    try await library.signInWithBrowser(to: url)
                }
                dismiss()
            } catch {
                self.error = PadSignInOutcome(error).message
            }
        }
    }
}
