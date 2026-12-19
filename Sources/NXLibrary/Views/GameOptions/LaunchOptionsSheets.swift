import NXLibraryCore
import SwiftUI

/// Focused modal sheet for editing per-game custom launch arguments.
/// Presented as a macOS sheet so `AppShellView.nativeDialogOwnsInput` and local key monitors
/// automatically pause gamepad/keyboard menu capture while typing.
struct LaunchArgumentsEditorSheet: View {
    let gameTitle: String
    let initialArguments: String
    let helperNote: String?
    let onSave: (String) -> String?
    let onCancel: () -> Void

    @State private var text: String
    @State private var saveError: String?
    @FocusState private var fieldFocused: Bool

    init(
        gameTitle: String,
        initialArguments: String,
        helperNote: String? = nil,
        onSave: @escaping (String) -> String?,
        onCancel: @escaping () -> Void
    ) {
        self.gameTitle = gameTitle
        self.initialArguments = initialArguments
        self.helperNote = helperNote
        self.onSave = onSave
        self.onCancel = onCancel
        self._text = State(initialValue: initialArguments)
    }

    private var tokenized: [String] {
        LaunchArgumentParser.tokenize(text)
    }

    private var hasContent: Bool {
        !LaunchArgumentParser.normalize(text).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("Launch Arguments"))
                    .font(.title3.weight(.semibold))
                Text(gameTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(L10n.text("Enter command-line flags passed to the game when launched. Use single or double quotes around arguments that contain spaces."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField(L10n.text("Example: -dx11 -windowed"), text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .focused($fieldFocused)
                .onSubmit { save() }
                .onChange(of: text) { _, _ in saveError = nil }

            if !tokenized.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.format("Parsed arguments (%lld)", [Int64(tokenized.count)]))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(tokenized.enumerated()), id: \.offset) { _, token in
                                Text(token)
                                    .font(.system(.caption, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.secondary.opacity(0.16), in: Capsule())
                            }
                        }
                    }
                }
            }

            if let helperNote, !helperNote.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text(helperNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            if let saveError, !saveError.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(saveError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                if hasContent || !LaunchArgumentParser.normalize(initialArguments).isEmpty {
                    Button(L10n.text("Clear")) {
                        text = ""
                        saveError = nil
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
                Button(L10n.text("Cancel"), role: .cancel) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
                Button(L10n.text("Save")) {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { fieldFocused = true }
    }

    private func save() {
        saveError = onSave(LaunchArgumentParser.normalize(text))
    }
}

/// Focused modal sheet for editing ordered key-value environment variables for a Windows game profile.
/// Validates keys against POSIX identifier rules (`[A-Za-z_][A-Za-z0-9_]*`) inline and blocks saving
/// until all keys are valid.
struct EnvironmentVariablesEditorSheet: View {
    let gameTitle: String
    let initialVariables: [LaunchEnvironmentVariable]
    let onSave: ([LaunchEnvironmentVariable]) -> String?
    let onCancel: () -> Void

    @State private var rows: [LaunchEnvironmentVariable]
    @State private var saveError: String?

    init(
        gameTitle: String,
        initialVariables: [LaunchEnvironmentVariable],
        onSave: @escaping ([LaunchEnvironmentVariable]) -> String?,
        onCancel: @escaping () -> Void
    ) {
        self.gameTitle = gameTitle
        self.initialVariables = initialVariables
        self.onSave = onSave
        self.onCancel = onCancel
        self._rows = State(initialValue: initialVariables)
    }

    private var hasValidationErrors: Bool {
        rows.contains { LaunchArgumentParser.environmentKeyError(for: $0.key) != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("Environment Variables"))
                    .font(.title3.weight(.semibold))
                Text(gameTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(L10n.text("Add per-game Wine or renderer overrides such as WINEDLLOVERRIDES. Values are redacted in diagnostic reports."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if rows.isEmpty {
                VStack(spacing: 8) {
                    Text(L10n.text("No custom environment variables configured."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button {
                        addRow()
                    } label: {
                        Label(L10n.text("Add Variable"), systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach($rows) { $pair in
                            let error = LaunchArgumentParser.environmentKeyError(for: pair.key)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    TextField("WINEDLLOVERRIDES", text: $pair.key)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(.body, design: .monospaced))
                                        .frame(width: 210)
                                    Text("=")
                                        .font(.system(.body, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    TextField("d3dcompiler_47=n,b", text: $pair.value)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(.body, design: .monospaced))
                                    Button(role: .destructive) {
                                        removeRow(id: pair.id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .help(L10n.text("Remove variable"))
                                }
                                if let error {
                                    Text(error)
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 260)
            }

            if let saveError, !saveError.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(saveError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Button {
                    addRow()
                } label: {
                    Label(L10n.text("Add Variable"), systemImage: "plus")
                }
                .buttonStyle(.bordered)

                if !rows.isEmpty {
                    Button(L10n.text("Clear All")) {
                        rows.removeAll()
                        saveError = nil
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button(L10n.text("Cancel"), role: .cancel) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button(L10n.text("Save")) {
                    guard !hasValidationErrors else { return }
                    let cleaned = rows.map { pair in
                        LaunchEnvironmentVariable(
                            id: pair.id,
                            key: pair.key.trimmingCharacters(in: .whitespacesAndNewlines),
                            value: pair.value
                        )
                    }
                    saveError = onSave(cleaned)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(hasValidationErrors)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 600)
        .onChange(of: rows) { _, _ in saveError = nil }
    }

    private func addRow() {
        saveError = nil
        rows.append(LaunchEnvironmentVariable(key: "", value: ""))
    }

    private func removeRow(id: UUID) {
        saveError = nil
        rows.removeAll { $0.id == id }
    }
}
