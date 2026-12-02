import Marfa
import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(PadDocument.self) private var document
    @Environment(PadWorkspace.self) private var workspace
    @State private var login = LoginItemSettings()
    @State private var settingsWindow: NSWindow?
    @State private var showingResetConfirmation = false
    @State private var resetting = false
    @FocusState private var editingDimension: String?
    @State private var signingIn = false
    @State private var editingProperties = false
    @State private var viewingTrash = false
    @State private var tagsText = ""
    @FocusState private var editingTags: Bool

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { general }
            Tab("Editor", systemImage: "text.alignleft") { editor }
            Tab("Files", systemImage: "doc") { files }
            Tab("Shortcuts", systemImage: "keyboard") { shortcuts }
            Tab("About", systemImage: "info.circle") { about }
        }
        // A shared initial size keeps tab changes still; the forms remain scrollable.
        .frame(minWidth: 460, idealWidth: 480, minHeight: 440, idealHeight: 660)
        .tint(settings.accentColor)
        .disabled(workspace.isTransitioning)
        .background(WindowReader { window in
            settingsWindow = window
            window.level = document.floating ? .floating : .normal
            document.settingsPresented = true
        })
        .background(SettingsEditingDismissal(isEditing: editingDimension != nil) {
            editingDimension = nil
        })
        .onChange(of: document.floating) { _, floating in
            settingsWindow?.level = floating ? .floating : .normal
        }
        .onAppear {
            document.settingsPresented = true
            document.isActive = false
            NSApp.activate()
            login.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if notification.object as? NSWindow === settingsWindow { releaseSettingsFocus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            if notification.object as? NSWindow === settingsWindow {
                document.settingsPresented = true
                document.isActive = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            guard notification.object as? NSWindow === settingsWindow,
                  !settings.isChangingActivationPolicy else { return }
            DispatchQueue.main.async {
                guard !settings.isChangingActivationPolicy else { return }
                // A color or file panel is still part of Settings, not dismissal to another app.
                if !NSApp.isActive || document.isActive { releaseSettingsFocus() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if document.settingsPresented, !settings.isChangingActivationPolicy { releaseSettingsFocus() }
        }
        .onChange(of: settings.isChangingActivationPolicy) { _, changing in
            guard !changing else { return }
            if settingsWindow?.isKeyWindow == true {
                document.settingsPresented = true
                document.isActive = false
            } else if !NSApp.isActive, document.settingsPresented {
                releaseSettingsFocus()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login.refresh() }
    }

    private func releaseSettingsFocus() {
        document.settingsPresented = false
        if !document.isActive { document.lostFocus() }
    }

    private var general: some View {
        @Bindable var settings = settings
        @Bindable var document = document
        return Form {
            Section("Appearance") {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0) }
                }
                .tint(.primary)
                .accessibilityIdentifier("appearance")
                Picker("Accent", selection: $settings.accent) {
                    ForEach(AccentChoice.allCases) { Text($0.title).tag($0) }
                }
                .tint(.primary)
                if settings.accent == .custom {
                    ColorPicker("Accent color", selection: Binding(get: { settings.accentColor }, set: { settings.setCustomAccent($0) }), supportsOpacity: false)
                }
                MenuBarIconPicker(selection: $settings.menuBarIcon)
                    .disabled(!settings.menuBarItem)
            }
            Section {
                Toggle("Open at login", isOn: Binding(get: { login.enabled }, set: { enabled in Task { await login.setEnabled(enabled) } }))
                    .disabled(login.updating)
                if login.status == .requiresApproval { Button("Allow in Login Items…") { login.openSystemSettings() }.tint(.primary) }
                if let error = login.error { Text(error).foregroundStyle(Color("ErrorColor")) }
                Picker("Open PadPad from", selection: Binding(
                    get: { settings.access },
                    set: { settings.setAccess($0, from: settingsWindow) }
                )) {
                    ForEach(AppAccess.visibleChoices) { Text($0.title).tag($0) }
                }
                .tint(.primary)
                .accessibilityIdentifier("appAccess")
            } header: { Text("PadPad") } footer: {
                Text("File windows appear in the Dock while they are open.")
                if let error = settings.activationPolicyError { Text(error).foregroundStyle(Color("ErrorColor")) }
            }
            Section {
                Toggle("Keep quick pad on top", isOn: $document.floating)
                    .accessibilityIdentifier("keepQuickPadOnTop")
                windowSize("Quick pad size", name: "Quick pad", width: $settings.quickPadWidth, height: $settings.quickPadHeight,
                           identifier: "quickPadDefault", optionsIdentifier: "quickPadSizeOptions",
                           useCurrent: { workspace.useCurrentQuickPadSize() },
                           restore: { settings.restoreQuickPadSize() })
                windowSize("File window size", name: "File window", width: $settings.fileWindowWidth, height: $settings.fileWindowHeight,
                           identifier: "fileWindowDefault", optionsIdentifier: "fileWindowSizeOptions",
                           canUseCurrent: workspace.canUseFileSize,
                           useCurrent: { workspace.useCurrentFileSize() },
                           restore: { settings.restoreFileWindowSize() })
                Toggle("Snap quick pad to default position", isOn: $settings.snapQuickPadToCenter)
                    .accessibilityIdentifier("snapQuickPad")
            } header: { Text("Windows") } footer: {
                Text("Width × height, in points.")
            }
        }.formStyle(.grouped)
    }

    private var editor: some View {
        @Bindable var settings = settings
        @Bindable var drafts = document.drafts
        return Form {
            Section {
                Toggle("Limit text width", isOn: $settings.limitTextWidth)
                    .accessibilityIdentifier("limitTextWidth")
                Picker("Column width", selection: $settings.textColumnWidthChoice) {
                    ForEach(TextColumnWidthChoice.allCases) { Text($0.title).tag($0) }
                }
                .tint(.primary)
                .disabled(!settings.limitTextWidth)
                .accessibilityIdentifier("textColumnWidthChoice")
                if settings.textColumnWidthChoice == .custom {
                    LabeledContent("Custom width") {
                        dimensionField(value: $settings.textColumnWidth, label: "Text column width",
                                       identifier: "textColumnWidth")
                        Text("pt").foregroundStyle(.secondary)
                    }
                    .disabled(!settings.limitTextWidth)
                }
            } header: { Text("Text") } footer: {
                Text("Keeps text centered in wider windows.")
            }
            Section {
                enabledFormats
                Picker("Default format", selection: $drafts.format) {
                    ForEach(drafts.enabledFormats) { format in
                        Text("\(format.name) (.\(format.rawValue))").tag(format)
                    }
                }
                .tint(.primary)
                .accessibilityIdentifier("defaultFormat")
                Toggle("Show format switch", isOn: $settings.showFormatToggle)
                    .accessibilityIdentifier("showFormatToggle")
            } header: { Text("Formats") } footer: {
                if workspace.marfa.settings.saveTo.convertsRichText { Text("Rich text pads go to Marfa as Markdown.") }
            }
        }.formStyle(.grouped)
    }

    private func windowSize(_ label: String, name: String, width: Binding<Double>, height: Binding<Double>,
                            identifier: String, optionsIdentifier: String, canUseCurrent: Bool = true,
                            useCurrent: @escaping () -> Void, restore: @escaping () -> Void) -> some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                dimensionField(value: width, label: "\(name) width", identifier: identifier + "Width")
                Text("×").foregroundStyle(.secondary)
                dimensionField(value: height, label: "\(name) height", identifier: identifier + "Height")
                SettingsOptionsMenu(label: "\(name) size options", identifier: optionsIdentifier,
                                    primaryTitle: "Use Current Size", primaryEnabled: canUseCurrent,
                                    primary: useCurrent, secondaryTitle: "Restore Default", secondary: restore)
                    .frame(width: 18, height: 22)
                    .padding(.leading, 2)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func dimensionField(value: Binding<Double>, label: String, identifier: String) -> some View {
        TextField(label, value: value, format: .number.precision(.fractionLength(0)))
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 52)
            .focused($editingDimension, equals: identifier)
            .onExitCommand { editingDimension = nil }
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }

    private var files: some View {
        @Bindable var drafts = document.drafts
        @Bindable var marfa = workspace.marfa.settings
        return Form {
            Section {
                Picker("Save to", selection: Binding(get: { marfa.saveTo }, set: chooseSaveTo)) {
                    Text(PadSaveDestination.thisMac.title).tag(PadSaveDestination.thisMac)
                    Text(marfa.isOn ? "Marfa" : "Marfa…").tag(PadSaveDestination.marfa)
                }
                .tint(.primary)
                .accessibilityIdentifier("saveDestination")
                switch marfa.saveTo {
                case .thisMac:
                    LabeledContent("Folder") {
                        HStack(spacing: 5) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: document.folder.path))
                                .resizable()
                                .frame(width: 16, height: 16)
                                .accessibilityHidden(true)
                            Text(document.folder.lastPathComponent)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .help(document.folder.path)
                        Button("Choose…") { Task { await document.chooseFolder(parent: settingsWindow) } }
                            .tint(.primary)
                            .accessibilityIdentifier("chooseSaveFolder")
                            .accessibilityLabel("Choose save folder")
                    }
                    Toggle("Copy path after saving", isOn: $drafts.copiesPathAfterSaving)
                        .accessibilityIdentifier("copyPathAfterSaving")
                case .marfa:
                    marfaAccount
                    Picker("Saved", selection: $marfa.saved) {
                        ForEach(PadMarfaPlace.allCases) { Text($0.title).tag($0) }
                    }
                    .tint(.primary)
                    .accessibilityIdentifier("marfaSaved")
                }
            } header: { Text("Saving") } footer: {
                if document.needsFolderSelection, !marfa.isOn {
                    Text("Choose a folder here or when you first save.")
                }
                if let error = document.folderError, !marfa.isOn { Text(error).foregroundStyle(Color("ErrorColor")) }
                if marfa.isOn, workspace.marfa.grantLacksType {
                    Text("Sign in again to save notes as this type.").foregroundStyle(Color("ErrorColor"))
                }
                if let error = workspace.marfaError { Text(error).foregroundStyle(Color("ErrorColor")) }
                if !marfa.isOn, let notice = workspace.marfa.signOutNotice { Text(notice) }
            }
            Section {
                if marfa.isOn {
                    Picker("Drafts", selection: $marfa.drafts) {
                        ForEach(PadMarfaDrafts.allCases) { Text($0.title).tag($0) }
                    }
                    .tint(.primary)
                    .accessibilityIdentifier("draftKeeping")
                } else {
                    Picker("Drafts", selection: $drafts.keeping) {
                        ForEach(PadDraftKeeping.allCases) { Text($0.title).tag($0) }
                    }
                    .tint(.primary)
                    .accessibilityIdentifier("draftKeeping")
                }
                Picker("Clear draft", selection: $drafts.reusePeriod) {
                    ForEach(PadReuse.allCases) { period in
                        Text(period.title).tag(period)
                    }
                }
                .tint(.primary)
                .accessibilityIdentifier("draftLifetime")
            } header: { Text("Drafts") } footer: {
                Text(Self.draftExplanation(drafts: drafts, marfa: marfa))
            }
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Name pattern").fixedSize()
                        Spacer(minLength: 0)
                        Text(namePreview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(namePreview)
                            .accessibilityLabel("Name example: \(namePreview)")
                    }
                    PadNameField(parts: $drafts.nameParts).frame(height: 34)
                }
                Toggle("Restart numbering each day", isOn: $drafts.resetsNumberDaily)
                    .accessibilityIdentifier("resetNumberDaily")
            } header: { Text("Names") } footer: {
                if marfa.isOn { Text("Used as each note’s title.") }
            }
            if marfa.isOn {
                Section("Notes") {
                    Picker("Save as", selection: Binding(get: { marfa.type }, set: { type in
                        Task { await workspace.marfa.chooseType(type) }
                    })) {
                        ForEach(typeChoices, id: \.id) { Text($0.title).tag($0.id) }
                    }
                    .tint(.primary)
                    .accessibilityIdentifier("marfaType")
                    TextField("Tags", text: $tagsText, prompt: Text("None"))
                        .focused($editingTags)
                        .onSubmit { marfa.setTags(PadMarfaSettings.tags(from: tagsText)) }
                        .onChange(of: editingTags) { _, editing in
                            if !editing { marfa.setTags(PadMarfaSettings.tags(from: tagsText)) }
                        }
                        .accessibilityIdentifier("marfaTags")
                    LabeledContent("Properties") {
                        Text(PadMarfaPropertyRows.summary(of: marfa.properties)).foregroundStyle(.secondary)
                        Button("Edit…") { editingProperties = true }
                            .tint(.primary)
                            .accessibilityIdentifier("editMarfaProperties")
                    }
                    Button("View Trash…") { viewingTrash = true }
                        .tint(.primary)
                        .accessibilityIdentifier("viewTrash")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { tagsText = marfa.tags.joined(separator: ", ") }
        .onChange(of: marfa.tags) { _, tags in
            if !editingTags { tagsText = tags.joined(separator: ", ") }
        }
        .sheet(isPresented: $signingIn) { PadMarfaSignInSheet(library: workspace.marfa) }
        .sheet(isPresented: $viewingTrash) { PadTrashSheet(library: workspace.marfa) }
        .sheet(isPresented: $editingProperties) {
            PadMarfaPropertiesSheet(properties: marfa.properties) { marfa.setProperties($0) }
        }
    }

    /// The owner's name over the address, with Sign Out…; Sign In… while the sign-in is gone or can't write the type.
    private var marfaAccount: some View {
        let library = workspace.marfa
        let address = library.settings.displayAddress
        return LabeledContent {
            if library.problem == .signedOut || library.grantLacksType {
                Button("Sign In…") { signingIn = true }
                    .tint(.primary)
                    .accessibilityIdentifier("marfaSignIn")
            } else {
                Button("Sign Out…") { Task { await workspace.signOutOfMarfa() } }
                    .tint(.primary)
                    .accessibilityIdentifier("marfaSignOut")
            }
        } label: {
            if let name = library.accountName {
                Text(name)
                Text(address)
            } else {
                Text(address)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("marfaAccount")
    }

    /// The types a note can be saved as, with the chosen one even before the copy lists it.
    private var typeChoices: [(id: String, title: String)] {
        let current = workspace.marfa.settings.type
        var choices = workspace.marfa.noteTypeChoices.map { (id: $0.id, title: $0.label ?? $0.id) }
        if !choices.contains(where: { $0.id == current }) {
            choices.insert((id: current, title: current == PadMarfaSettings.defaultType ? "Note" : current), at: 0)
        }
        return choices
    }

    private var namePreview: String {
        workspace.marfa.settings.isOn ? document.drafts.nextNoteTitle(now: .now) : document.namePreview
    }

    /// Choosing Marfa while no usable sign-in is kept opens Sign In; canceling it keeps This Mac.
    private func chooseSaveTo(_ choice: PadSaveDestination) {
        switch choice {
        case .thisMac: workspace.marfa.settings.saveTo = .thisMac
        case .marfa: if !workspace.marfa.chooseMarfa() { signingIn = true }
        }
    }

    private var enabledFormats: some View {
        LabeledContent("Enabled formats") {
            EnabledFormatsPicker(enabledFormats: document.drafts.enabledFormats) { format, enabled in
                document.drafts.setFormatEnabled(format, enabled: enabled)
            }
            .fixedSize()
        }
    }

    /// The Drafts footer: when unsaved drafts clear, and where they go.
    static func draftExplanation(drafts: PadDraftSettings, marfa: PadMarfaSettings) -> String {
        if marfa.isOn {
            switch marfa.drafts {
            case .untilCleared: return "Unsaved drafts clear \(drafts.clearingDescription)."
            case .feed: return "Cleared drafts stay in your Marfa feed."
            case .library: return "Cleared drafts stay in your Marfa library."
            }
        }
        switch drafts.keeping {
        case .folder:
            let next = drafts.reusePeriod == .alwaysNew ? "each time you open PadPad" : "\(drafts.reusePeriod.title) later"
            return "PadPad saves drafts when you close it, and starts a new one \(next)."
        case .untilCleared: return "Unsaved drafts clear \(drafts.clearingDescription)."
        }
    }

    private var about: some View {
        @Bindable var diagnostics = settings.diagnostics
        return Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                        .resizable()
                        .frame(width: 48, height: 48)
                        .accessibilityHidden(true)
                    LabeledContent(Bundle.main.displayName, value: "\(Bundle.main.shortVersion) (\(Bundle.main.buildNumber))")
                }
                Text("A place for text, Markdown, and rich text.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Record diagnostic activity", isOn: $diagnostics.enabled)
                    .accessibilityIdentifier("recordDiagnosticActivity")
                Button("Save Diagnostic Report…") {
                    let parent = NSApp.keyWindow
                    Task { await settings.diagnostics.saveReport(parent: parent) }
                }
                .tint(.primary)
                .disabled(!diagnostics.enabled)
                .accessibilityIdentifier("saveDiagnosticReport")
                if let error = settings.diagnostics.exportError {
                    Text(error).foregroundStyle(Color("ErrorColor"))
                }
            } header: { Text("Diagnostics") } footer: {
                Text("Records activity locally, without your writing.")
            }
            Section {
                Link("Website", destination: URL(string: "https://padpad.cyzr.me")!)
                Link("Source Code", destination: URL(string: "https://github.com/aicayzer/padpad")!)
                Link("Privacy Policy", destination: URL(string: "https://padpad.cyzr.me/privacy")!)
                Link("License", destination: URL(string: "https://github.com/aicayzer/padpad/blob/main/LICENSE")!)
            } footer: {
                if let error = workspace.resetError {
                    Text(error).foregroundStyle(Color("ErrorColor"))
                }
                HStack {
                    Spacer()
                    Button("Reset App…") { showingResetConfirmation = true }
                        .disabled(resetting)
                        .accessibilityIdentifier("resetApp")
                        .help("Restore default settings while keeping your writing and saved files")
                }
                .padding(.top, 8)
            }
            .tint(.primary)
        }.formStyle(.grouped)
        .alert("Reset PadPad?", isPresented: $showingResetConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Reset App", role: .destructive) {
                resetting = true
                Task {
                    await workspace.resetApp()
                    login.refresh()
                    resetting = false
                }
            }
        } message: {
            Text("Your settings will return to their defaults. Your writing and saved files will be kept.")
        }
    }

    private var shortcuts: some View {
        Form {
            Section("Global shortcut") {
                GlobalShortcutSetting(shortcuts: document.editingShortcuts)
            }
            Section {
                EditingShortcutSettings(shortcuts: document.editingShortcuts,
                                        actions: [.newFile, .open, .allNotes, .save, .saveAs, .copyAllContents,
                                                  .copyPath, .restoreDefaultSize])
            } header: {
                Text("In PadPad")
            } footer: {
                VStack(alignment: .trailing, spacing: 8) {
                    if let error = document.editingShortcuts.error {
                        Text(error).foregroundStyle(Color("ErrorColor")).font(.caption)
                    }
                    HStack {
                        Spacer()
                        Button("Restore Defaults") { document.editingShortcuts.restoreDefaults() }
                            .tint(.primary)
                            .disabled(document.editingShortcuts.isDefault)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.formStyle(.grouped)
    }
}
