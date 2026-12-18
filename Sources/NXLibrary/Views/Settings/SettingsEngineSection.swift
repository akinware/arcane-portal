import ArcanePorting
import NXLibraryCore
import SwiftUI

struct SettingsEngineSection: View {
    @ObservedObject var viewModel: AppViewModel
    /// Engine, upstream and Newest engine (`SetupModel`), observed on their own.
    @ObservedObject var setup: SetupModel
    @ObservedObject var settings: AppSettingsStore
    let onActions: ([SettingsRowAction]) -> Void

    @Environment(\.seleneFocusedRowID) private var focusedRowTitle
    @Environment(\.seleneFocusedButton) private var focusedButton
    @Environment(\.nxAppLocale) private var localization
    private var configurationLocked: Bool { viewModel.isBuilding || viewModel.isUpdatingApp }

    var body: some View {
        VStack(spacing: 9) {
            SeleneRow("Engine repository",
                      subtitle: "The upstream nxnative checkout used for builds. Updates stay manual.") {
                HStack(spacing: 10) {
                    Text(setup.nxnativePath.isEmpty ? L10n.text("Not selected") : setup.nxnativePath)
                        .seleneFont(15, .medium)
                        .foregroundColor(SeleneTheme.ink.opacity(0.62))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 300, alignment: .trailing)
                    Button(L10n.text("Change")) { setup.selectNxnativeFolder() }
                        .buttonStyle(.plain)
                        .seleneFont(14, .semibold)
                        .foregroundColor(SeleneTheme.glyph)
                        .disabled(configurationLocked)
                    Button(L10n.text("Reveal")) {
                        viewModel.revealInFinder(url: URL(fileURLWithPath: setup.nxnativePath))
                    }
                    .buttonStyle(.plain)
                    .seleneFont(14, .semibold)
                    .foregroundColor(SeleneTheme.ink60)
                    .disabled(!setup.isNxnativeValid)
                }
            }

            SeleneValueRow("Pinned commit", value: seleneShort(viewModel.pinnedEngineCommit))
            SeleneValueRow("Current commit", value: seleneShort(setup.currentEngineCommit))

            SelenePanel(L10n.text("Compatibility"),
                        info: L10n.text("Audits the local engine commit, working tree cleanliness, installed Metal compiler, and required CLI flags against the certified toolchain lock.")) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(statusText)
                        .seleneFont(15, .semibold)
                        .foregroundColor(statusColor)
                    Spacer()
                    Button(L10n.text("Re-check")) { setup.detectEnvironment() }
                        .buttonStyle(.plain)
                        .seleneFont(14, .semibold)
                        .foregroundColor(SeleneTheme.glyph)
                        .disabled(configurationLocked)
                }

                if let message = setup.toolchainGateSummary?.message {
                    Text(message)
                        .seleneFont(14)
                        .foregroundColor(statusColor)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let report = setup.compatibilityReport {
                    ForEach(report.checks, id: \.id) { check in
                        checkRow(title: check.title, status: check.status, detail: detail(for: check),
                                 metal: check.id == "metal" ? report.metal : nil)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Running the compatibility check..."))
                            .seleneFont(15)
                            .foregroundColor(SeleneTheme.ink60)
                    }
                }

                if let environment = setup.environmentStatus {
                    Divider().overlay(SeleneTheme.ink15)
                    buildRow("Xcode", ok: environment.xcodeVersion != nil,
                             detail: environment.xcodeVersion ?? L10n.text("not found"))
                    buildRow("Metal compiler", ok: environment.metalVersion != nil,
                             detail: environment.metalVersion ?? L10n.text("not found"))
                    buildRow(L10n.text("Python and build tools"), ok: environment.pythonURL != nil,
                             detail: runtimeDetail(environment))
                    ForEach(environment.tools) { tool in
                        buildRow(tool.name, ok: tool.ok, detail: tool.detail)
                    }

                    if !environment.issues.isEmpty {
                        Text(environment.issues.joined(separator: " · "))
                            .seleneFont(13, .regular, design: .monospaced)
                            .foregroundColor(SeleneTheme.untested)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .seleneRowFocus(focusedRowTitle == "Compatibility", radius: SeleneTheme.cardRadius)

            SeleneToggleRow("Check engine at launch",
                            subtitle: "Verify the pinned engine commit and toolchain when the app starts.",
                            info: "Checks the nxnative checkout against the certified engine commit and confirms your installed Metal compiler matches the lock file before builds are attempted.",
                            isOn: $settings.settings.checkEngineAtLaunch)

            SeleneRow("Untested toolchain override",
                      subtitle: overrideSubtitle,
                      info: "Permits building games when the toolchain differs from the certified engine and Metal combination shown above. Passes --allow-other-metal to nxnative. Builds are recorded as unverified.") {
                let overrideTitle = L10n.text("Untested toolchain override", context: localization)
                Toggle(overrideTitle, isOn: overrideBinding)
                    .labelsHidden()
                    .toggleStyle(SeleneToggleStyle(label: overrideTitle))
                    .disabled(!canChangeOverride)
                    .accessibilityValue(setup.allowUntestedToolchain ? L10n.text("On", context: localization) : L10n.text("Off", context: localization))
            }

            SeleneButtonRow("Upstream",
                            subtitle: upstreamSubtitle,
                            buttonTitle: upstreamButtonTitle) {
                setup.checkUpstreamChangelog()
            }

            if setup.usesNewestEngine || setup.newestEngineOffer != nil {
                newestEngineRow
            }

            if case .loaded(let status) = setup.upstreamState {
                upstreamCommitsPanel(status)

                SeleneButtonRow("Compare",
                                subtitle: status.isUpToDate
                                    ? "The pinned commit matches upstream main."
                                    : "Open the commit comparison on GitHub.",
                                buttonTitle: "Open GitHub") {
                    setup.openUpstreamCompare()
                }
            }

            SeleneButtonRow("Setup",
                            subtitle: "Open the Setup check: what Arcane Portal needs and what is ready.",
                            buttonTitle: "Open Setup") {
                viewModel.reopenSetup()
            }
            .disabled(configurationLocked)
        }
        .onAppear {
            setup.prepareBuildEnvironmentIfNeeded()
            publishActions()
        }
        .onChange(of: setup.allowUntestedToolchain) { publishActions() }
        .onChange(of: setup.compatibilityReport?.ok) { publishActions() }
        .onChange(of: setup.upstreamState) { publishActions() }
        .onChange(of: setup.newestEngineChoice) { publishActions() }
        .onChange(of: setup.newestEngineReadiness) { publishActions() }
        .onChange(of: setup.isSwitchingEngine) { publishActions() }
        .onChange(of: viewModel.isBuilding) { publishActions() }
        .onChange(of: viewModel.isUpdatingApp) { publishActions() }
    }

    private func confirmOverride() {
        viewModel.showSettingsNotice(title: L10n.text("Enable untested toolchain?"),
                                     message: L10n.text("The engine and compiler do not match the certified combination. Builds may fail or show incorrect graphics and will be marked as untested."),
                                     actionTitle: L10n.text("Enable"), cancelTitle: L10n.text("Cancel")) {
            guard !configurationLocked else { return }
            setup.allowUntestedToolchain = true
        }
    }

    private var overrideBinding: Binding<Bool> {
        Binding(
            get: { setup.allowUntestedToolchain },
            set: { newValue in
                if newValue {
                    confirmOverride()
                } else {
                    setup.allowUntestedToolchain = false
                }
            }
        )
    }

    private var canChangeOverride: Bool {
        ToolchainGateCopy.canChangeOverride(certified: setup.compatibilityReport?.ok,
                                            overrideOn: setup.allowUntestedToolchain, locked: configurationLocked,
                                            newest: setup.usesNewestEngine)
    }

    private var overrideSubtitle: String {
        if setup.usesNewestEngine { return L10n.text("On while you use the newest engine.") }
        guard let report = setup.compatibilityReport else {
            return L10n.text("Available when the compatibility gate blocks a build.")
        }
        if report.ok {
            return L10n.text("Not needed: the current toolchain is certified.")
        }
        if setup.toolchainGateSummary?.tone == .info {
            return L10n.text("Recommended for your newer Metal compiler: builds are recorded as untested.")
        }
        return L10n.text("Build anyway, recorded as untested. Corrupted graphics are a known risk.")
    }

    private var statusText: String {
        setup.toolchainGateSummary?.label ?? L10n.text("Checking")
    }

    private var statusColor: Color {
        guard let summary = setup.toolchainGateSummary else { return SeleneTheme.ink60 }
        switch summary.tone {
        case .certified: return SeleneTheme.success
        case .info: return SeleneTheme.glyph
        case .warning, .override, .newest: return SeleneTheme.untested
        case .blocked: return SeleneTheme.danger
        }
    }

    private var upstreamSubtitle: String {
        switch setup.upstreamState {
        case .idle:
            return L10n.text("See how this version's engine compares with seedds/nxnative main.")
        case .checking:
            return L10n.text("Asking GitHub for the latest commits...")
        case .loaded(let status):
            return UpstreamCopy.subtitle(upToDate: status.isUpToDate, newCommits: status.newCommitsCount)
        case .failed(let message):
            return message
        }
    }

    // MARK: - Newest engine

    /// The player's way to build with nxnative main before Arcane has tested it: an orange dot and one
    /// sentence, no alarm. Setup's engine card says the same.
    private var newestEngineRow: some View {
        SeleneRow("Newest engine", subtitle: newestSubtitle, info: NewestEngineCopy.info) {
            HStack(spacing: 10) {
                if setup.usesNewestEngine {
                    Circle()
                        .fill(SeleneTheme.untested)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(L10n.text("In use"))
                        .seleneFont(14, .semibold)
                        .foregroundColor(SeleneTheme.untested)
                }
                if setup.isSwitchingEngine {
                    Text(L10n.text("Switching…"))
                        .seleneFont(15, .semibold)
                        .foregroundColor(SeleneTheme.ink60)
                } else {
                    let actions = setup.newestEngineActions
                    ForEach(Array(actions.enumerated()), id: \.element) { index, action in
                        // With two buttons, the one Left and Right put the focus on carries the focus ring.
                        let focused = actions.count > 1 && setup.canSwitchEngine
                            && focusedRowTitle == "Newest engine" && focusedButton == index
                        Button(newestTitle(action)) { newestAction(action) }
                            .buttonStyle(.plain)
                            .seleneFont(15, .semibold)
                            .foregroundColor(setup.canSwitchEngine ? SeleneTheme.glyph : SeleneTheme.ink60)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .overlay {
                                Capsule()
                                    .strokeBorder(SeleneTheme.focus, lineWidth: 2)
                                    .opacity(focused ? 1 : 0)
                            }
                            .animation(SeleneTheme.focusIn, value: focused)
                            .disabled(!setup.canSwitchEngine)
                    }
                }
            }
        }
    }

    private var newestNeedsNewerApp: String? {
        if case .needsNewerApp(let metal) = setup.newestEngineReadiness { return metal }
        return nil
    }

    private var newestSubtitle: String {
        if setup.isSwitchingEngine { return L10n.text("Switching the engine…") }
        if let choice = setup.newestEngineChoice {
            var base = L10n.format("%@ In use: %@, ", [String(describing: NewestEngineCopy.note), String(describing: choice.shortCommit)])
                + L10n.format("%@ of the tested %@.", [String(describing: NewestEngineCopy.ahead(choice.aheadBy)), String(describing: seleneShort(viewModel.pinnedEngineCommit))])
            if setup.newestEngineActions.contains(.update), let offer = setup.newestEngineOffer {
                base += " " + NewestEngineCopy.update(choice: choice, main: offer.upstreamCommit,
                                                      aheadBy: offer.newCommitsCount)
            } else if let metal = newestNeedsNewerApp {
                base += " " + NewestEngineCopy.needsNewerApp(metal: metal)
            }
            return setup.newestEngineProblem.map { "\(base) \($0)" } ?? base
        }
        if let metal = newestNeedsNewerApp { return NewestEngineCopy.needsNewerApp(metal: metal) }
        if let problem = setup.newestEngineProblem { return problem }
        guard let offer = setup.newestEngineOffer else { return NewestEngineCopy.note }
        return NewestEngineCopy.offer(commit: offer.upstreamCommit, aheadBy: offer.newCommitsCount)
    }

    private func newestTitle(_ action: NewestEngineAction) -> String {
        switch action {
        case .useNewest: return L10n.text("Use newest")
        case .update: return "Update"
        case .backToTested: return "Back to tested"
        }
    }

    private func newestAction(_ action: NewestEngineAction) {
        guard setup.canSwitchEngine else { return }
        switch action {
        case .useNewest, .update: setup.useNewestEngine()
        case .backToTested: setup.useTestedEngine()
        }
    }

    private var upstreamButtonTitle: String {
        if case .checking = setup.upstreamState { return L10n.text("Checking...") }
        return L10n.text("Check")
    }

    /// Ten commits, or down to the one in use when it is further down, so its tag is always on screen.
    private func shownCommitCount(_ status: UpstreamStatus, marks: [String: UpstreamCommitMark]) -> Int {
        guard let index = status.commits.firstIndex(where: { marks[$0.sha] == .inUse }) else { return 10 }
        return max(10, index + 1)
    }

    /// In use (green) on the commit the newest engine is at, New (orange) on the commits above it.
    private func commitMark(_ mark: UpstreamCommitMark) -> some View {
        let color = mark == .inUse ? SeleneTheme.success : SeleneTheme.untested
        return Text(mark == .inUse ? "In use" : L10n.text("New"))
            .seleneFont(12, .bold)
            .foregroundColor(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.16))
            .clipShape(Capsule())
            .padding(.bottom, 2)
    }

    @ViewBuilder
    private func upstreamCommitsPanel(_ status: UpstreamStatus) -> some View {
        if !status.commits.isEmpty {
            let marks = NewestEngine.marks(status.commits, inUse: setup.newestEngineChoice?.commit)
            let shown = shownCommitCount(status, marks: marks)
            SelenePanel(L10n.format("Upstream Commits (%@ newer)", [String(describing: status.newCommitsCount)])) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(status.commits.prefix(shown)) { commit in
                        HStack(alignment: .top, spacing: 10) {
                            Text(commit.shortSha)
                                .seleneFont(14, .bold, design: .monospaced)
                                .foregroundColor(SeleneTheme.glyph)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(SeleneTheme.glyph.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                if let mark = marks[commit.sha] {
                                    commitMark(mark)
                                }
                                Text(commit.subject)
                                    .seleneFont(15, .medium)
                                    .foregroundColor(SeleneTheme.ink)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)

                                HStack(spacing: 6) {
                                    Text(commit.author)
                                        .seleneFont(13)
                                        .foregroundColor(SeleneTheme.ink60)
                                    if !commit.date.isEmpty {
                                        Text("·")
                                            .seleneFont(13)
                                            .foregroundColor(SeleneTheme.ink60.opacity(0.5))
                                        Text(formattedCommitDate(commit.date))
                                            .seleneFont(13)
                                            .foregroundColor(SeleneTheme.ink60)
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        if commit.id != status.commits.prefix(shown).last?.id {
                            Divider()
                                .background(SeleneTheme.ink15)
                        }
                    }

                    if status.commits.count > shown {
                        HStack {
                            Text(L10n.format("+ %@ more commits upstream", [String(describing: status.commits.count - shown)]))
                                .seleneFont(14, .medium)
                                .foregroundColor(SeleneTheme.ink60)
                            Spacer()
                            Button(L10n.text("View all on GitHub")) {
                                setup.openUpstreamCompare()
                            }
                            .buttonStyle(.plain)
                            .seleneFont(14, .semibold)
                            .foregroundColor(SeleneTheme.glyph)
                        }
                        .padding(.top, 4)
                    }
                }
            }
            .seleneRowFocus(focusedRowTitle == "Upstream Commits", radius: SeleneTheme.cardRadius)
        }
    }

    private func formattedCommitDate(_ raw: String) -> String {
        let isoFormatter = ISO8601DateFormatter()
        guard let date = isoFormatter.date(from: raw) else { return raw }
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .abbreviated
        return relative.localizedString(for: date, relativeTo: Date())
    }

    private func detail(for check: CompatibilityCheck) -> String {
        if check.id == "metal" {
            let installed = setup.installedMetalVersion ?? "unknown"
            let required = setup.requiredMetalVersion ?? "unknown"
            return L10n.format("installed %@ · required %@", [String(describing: installed), String(describing: required)])
        }
        return check.detail
    }

    /// `metal` (the Metal row only): a newer compiler reads as information, an older one as a warning, not as BLOCK.
    private func checkRow(title: String, status: CheckStatus, detail: String, metal: MetalStanding? = nil) -> some View {
        let look = rowLook(status: status, metal: metal)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: look.icon)
                .seleneFont(15, .bold)
                .foregroundColor(look.color)
                .frame(width: 14)
            Text(title)
                .seleneFont(15, .semibold)
                .foregroundColor(SeleneTheme.ink)
                .frame(width: 96, alignment: .leading)
            Text(detail)
                .seleneFont(13, .regular, design: .monospaced)
                .foregroundColor(SeleneTheme.ink60)
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Text(look.badge)
                .seleneFont(11, .bold, design: .monospaced)
                .foregroundColor(look.color)
        }
    }

    private func rowLook(status: CheckStatus, metal: MetalStanding?) -> (icon: String, color: Color, badge: String) {
        switch metal {
        case .newer: return ("info.circle.fill", SeleneTheme.glyph, L10n.text("NEWER"))
        case .older: return ("exclamationmark.triangle.fill", SeleneTheme.untested, L10n.text("OLDER"))
        default: return (icon(for: status), color(for: status), status.rawValue.uppercased())
        }
    }

    private func runtimeDetail(_ environment: EnvironmentStatus) -> String {
        guard let python = environment.pythonURL else { return "missing" }
        if setup.engineToolchain.isBundled {
            return BundledRuntime.locate()?.versionSummary() ?? L10n.text("Included in Arcane Portal")
        }
        return L10n.format("Developer build: %@", [String(describing: python.path)])
    }

    private func buildRow(_ title: String, ok: Bool, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .seleneFont(13, .bold)
                .foregroundColor(ok ? SeleneTheme.success : SeleneTheme.danger)
                .frame(width: 13)
            Text(title)
                .seleneFont(14, .semibold)
                .foregroundColor(SeleneTheme.ink.opacity(0.9))
                .frame(width: 116, alignment: .leading)
            Text(detail)
                .seleneFont(13, .regular, design: .monospaced)
                .foregroundColor(SeleneTheme.ink60)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    private func icon(for status: CheckStatus) -> String {
        switch status {
        case .pass: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .block: return "xmark.octagon.fill"
        }
    }

    private func color(for status: CheckStatus) -> Color {
        switch status {
        case .pass: return SeleneTheme.success
        case .warn: return SeleneTheme.untested
        case .block: return SeleneTheme.danger
        }
    }

    private func publishActions() {
        var actions: [SettingsRowAction] = [
            .init(id: "repo", title: "Engine repository", isEnabled: !configurationLocked) {
                setup.selectNxnativeFolder()
            },
            .init(id: "recheck", title: "Compatibility", isEnabled: !configurationLocked) {
                setup.detectEnvironment()
            },
            .init(id: "engineAtLaunch", title: "Check engine at launch") {
                settings.settings.checkEngineAtLaunch.toggle()
            },
            .init(id: "override", title: "Untested toolchain override",
                  isEnabled: canChangeOverride) {
                if setup.allowUntestedToolchain {
                    setup.allowUntestedToolchain = false
                } else {
                    confirmOverride()
                }
            },
            .init(id: "upstream", title: "Upstream") {
                setup.checkUpstreamChangelog()
            }
        ]
        // Keyboard and controller: the row's first button (Update once main has moved on) is in focus first; Right moves
        // to the second (Back to tested), and A or Return presses the one in focus.
        if let pad = NewestEngine.controller(setup.newestEngineActions) {
            let secondary = pad.secondary.map { action in (title: newestTitle(action), activate: { newestAction(action) }) }
            actions.append(.init(id: "newest", title: "Newest engine", isEnabled: setup.canSwitchEngine,
                                 secondary: secondary) {
                    newestAction(pad.primary)
                })
        }
        if case .loaded = setup.upstreamState {
            actions.append(.init(id: "compare", title: "Compare") {
                setup.openUpstreamCompare()
            })
        }
        actions.append(.init(id: "setup", title: "Setup", isEnabled: !configurationLocked) {
            viewModel.reopenSetup()
        })
        onActions(actions)
    }
}
