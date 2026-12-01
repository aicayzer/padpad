import AppKit
import Marfa
import Observation
import SwiftUI

/// The list behind All Notes: every note of the chosen type in the working copy, newest first, narrowed by a search.
@MainActor
@Observable
final class PadAllNotesModel {
    var query = "" {
        didSet { if query != oldValue { search() } }
    }
    private(set) var notes: [Item] = []
    private(set) var isLoading = false
    private(set) var failed = false
    var selection: String?
    private let library: PadMarfaLibrary
    @ObservationIgnored private var task: Task<Void, Never>?

    init(library: PadMarfaLibrary) {
        self.library = library
    }

    var selectedNote: Item? { notes.first { $0.id == selection } }

    /// What the list holds, in words, for the type Save as names.
    private(set) var subtitle = PadAllNotesModel.subtitle(type: PadMarfaSettings.defaultType, label: nil)

    /// "Every note in your Marfa" for notes; any other type by the label Save as shows.
    static func subtitle(type: String, label: String?) -> String {
        if type == PadMarfaSettings.defaultType { return "Every note in your Marfa, newest first" }
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else {
            return "Every item of this type in your Marfa, newest first"
        }
        return "Every “\(label)” item in your Marfa, newest first"
    }

    func search() {
        task?.cancel()
        let query = query
        isLoading = true
        task = Task { [weak self, library] in
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            let found = try? await library.searchNotes(query)
            let subtitle = Self.subtitle(type: library.settings.type, label: await library.typeLabel())
            guard !Task.isCancelled, let self else { return }
            self.subtitle = subtitle
            failed = found == nil
            notes = found ?? []
            if let selection, !notes.contains(where: { $0.id == selection }) { self.selection = nil }
            isLoading = false
        }
    }

    func cancel() { task?.cancel() }
}

struct PadAllNotesView: View {
    @Bindable var model: PadAllNotesModel
    let open: (Item) -> Void
    let trash: (Item) -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("All Notes").font(.headline)
                Text(model.subtitle).foregroundStyle(.secondary)
            }
            TextField("Search", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("allNotesSearch")
            List(model.notes, id: \.id, selection: $model.selection) { note in
                HStack(alignment: .firstTextBaseline) {
                    Text(PadWorkspace.noteName(note)).lineLimit(1)
                    Spacer()
                    if let date = note.updatedDate {
                        Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .tag(note.id)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if ids.count == 1, let note = model.notes.first(where: { ids.contains($0.id) }) {
                    Button("Move to Trash") { trash(note) }
                }
            } primaryAction: { ids in
                if let id = ids.first, let note = model.notes.first(where: { $0.id == id }) { open(note) }
            }
            .onDeleteCommand { if let note = model.selectedNote { trash(note) } }
            .overlay {
                if model.notes.isEmpty, !model.isLoading {
                    Text(model.failed ? "Notes are unavailable." : model.query.isEmpty ? "No Notes" : "No Results")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("allNotesList")
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Open") { if let note = model.selectedNote { open(note) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.selectedNote == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 420, minHeight: 360)
        .onAppear { model.search() }
    }
}

/// The All Notes window. One at a time; choosing All Notes again brings it forward.
final class PadAllNotesWindow: NSWindow, NSWindowDelegate {
    private let model: PadAllNotesModel
    private let onClose: () -> Void

    init(library: PadMarfaLibrary, open: @escaping (Item) -> Void, trash: @escaping (Item, NSWindow) -> Void,
         onClose: @escaping () -> Void) {
        model = PadAllNotesModel(library: library)
        self.onClose = onClose
        super.init(contentRect: NSRect(x: 0, y: 0, width: 480, height: 440),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = "All Notes"
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        delegate = self
        contentView = NSHostingView(rootView: PadAllNotesView(model: model, open: { [weak self] note in
            open(note)
            self?.close()
        }, trash: { [weak self] note in
            if let self { trash(note, self) }
        }, close: { [weak self] in self?.close() }))
        center()
    }

    /// Lists the notes again, after the copy changed, so a row never shows text the copy no longer holds.
    func refresh() {
        guard isVisible else { return }
        model.search()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.search()
    }

    func windowWillClose(_ notification: Notification) {
        model.cancel()
        onClose()
    }
}

/// The notes in the Trash, each with Restore. PadPad offers no permanent delete: that takes a power it doesn't ask for
/// at sign-in.
struct PadTrashSheet: View {
    let library: PadMarfaLibrary
    @Environment(\.dismiss) private var dismiss
    /// Nil until the Trash has been read.
    @State private var notes: [PadTrashedNote]?
    @State private var problem: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trash").font(.headline)
            Group {
                if let notes, !notes.isEmpty {
                    List(notes) { row($0) }
                        .accessibilityIdentifier("trashList")
                } else if notes != nil {
                    Text("The Trash is empty.").foregroundStyle(.secondary)
                } else if problem == nil {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(Color("ErrorColor"))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("trashProblem")
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 420, height: 360)
        .tint(.primary)
        .task { await read() }
    }

    private func row(_ note: PadTrashedNote) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(note.name).lineLimit(1)
                if let date = note.trashedAt {
                    Text("Moved to the Trash \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Restore") { restore(note) }
        }
        .disabled(working)
    }

    private func restore(_ note: PadTrashedNote) {
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                try await library.restore(note)
                notes?.removeAll { $0.id == note.id }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func read() async {
        do {
            notes = try await library.trashedNotes()
            problem = nil
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}
