import Marfa
import SwiftUI

/// The rows of the Properties sheet: a name and a value each, read from and written back to the properties every new
/// note gets.
struct PadMarfaPropertyRows: Equatable {
    struct Row: Identifiable, Equatable {
        let id: UUID
        var name: String
        var value: String
        /// The value the row was read with, kept as it is while its text is unchanged.
        let original: JSONValue?

        init(id: UUID = UUID(), name: String = "", value: String = "", original: JSONValue? = nil) {
            self.id = id
            self.name = name
            self.value = value
            self.original = original
        }

        var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

        /// The value as it goes to Marfa. Text that is valid JSON, such as `42`, `true` or `["a", "b"]`, is read as
        /// JSON; anything else is text.
        var json: JSONValue {
            if let original, value == Self.text(of: original) { return original }
            if let parsed = try? JSONValue(json: value) { return parsed }
            return .string(value)
        }

        /// A value as the sheet shows it: a string as its text, anything else as JSON.
        static func text(of value: JSONValue) -> String {
            if case .string(let text) = value { return text }
            return (try? value.json()) ?? value.description
        }
    }

    var rows: [Row]

    init(_ object: JSONObject) {
        rows = object.map { Row(name: $0.key, value: Row.text(of: $0.value), original: $0.value) }
    }

    mutating func add() -> UUID {
        let row = Row()
        rows.append(row)
        return row.id
    }

    mutating func remove(_ id: UUID) {
        rows.removeAll { $0.id == id }
    }

    /// Names more than one row uses.
    var duplicateNames: Set<String> {
        var seen = Set<String>()
        var repeated = Set<String>()
        for name in rows.map(\.trimmedName) where !name.isEmpty {
            if !seen.insert(name).inserted { repeated.insert(name) }
        }
        return repeated
    }

    /// A row with a value but no name can't be kept.
    var hasUnnamedValue: Bool {
        rows.contains { $0.trimmedName.isEmpty && !$0.value.isEmpty }
    }

    var canSave: Bool { duplicateNames.isEmpty && !hasUnnamedValue }

    /// The properties, in the rows' order. Rows with neither name nor value are left out.
    var object: JSONObject {
        JSONObject(rows.filter { !$0.trimmedName.isEmpty }.map { ($0.trimmedName, $0.json) })
    }

    /// What the Properties row says beside Edit….
    static func summary(of object: JSONObject) -> String {
        switch object.count {
        case 0: "None"
        case 1: "1 property"
        default: "\(object.count) properties"
        }
    }
}

/// Edits the properties every new note gets.
struct PadMarfaPropertiesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rows: PadMarfaPropertyRows
    @State private var selection: UUID?
    private let save: (JSONObject) -> Void

    init(properties: JSONObject, save: @escaping (JSONObject) -> Void) {
        _rows = State(initialValue: PadMarfaPropertyRows(properties))
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Properties").font(.headline)
                Text("Every new note gets these properties.").foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                Table($rows.rows, selection: $selection) {
                    TableColumn("Name") { $row in
                        TextField("Name", text: $row.name).labelsHidden()
                            .foregroundStyle(rows.duplicateNames.contains(row.trimmedName) ? Color("ErrorColor") : .primary)
                    }
                    TableColumn("Value") { $row in
                        TextField("Value", text: $row.value).labelsHidden()
                    }
                }
                .frame(minHeight: 160)
                .accessibilityIdentifier("marfaProperties")
                Divider()
                HStack(spacing: 0) {
                    Button { selection = rows.add() } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                        .accessibilityLabel("Add Property")
                        .accessibilityIdentifier("addMarfaProperty")
                    Divider().frame(height: 16)
                    Button {
                        if let selection { rows.remove(selection) }
                        selection = nil
                    } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                        .disabled(selection == nil)
                        .accessibilityLabel("Remove Property")
                        .accessibilityIdentifier("removeMarfaProperty")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(2)
            }
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
            if !rows.duplicateNames.isEmpty {
                Text("Each property needs its own name.").foregroundStyle(Color("ErrorColor"))
            } else if rows.hasUnnamedValue {
                Text("Each property needs a name.").foregroundStyle(Color("ErrorColor"))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    save(rows.object)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!rows.canSave)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
