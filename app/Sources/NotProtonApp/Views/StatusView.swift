// 'Status' view, see SystemStatus for actual logic

import SwiftUI

enum StatusTone: Sendable {
    case ok, info, warning, bad, neutral

    var symbol: String {
        switch self {
        case .ok: "circle.fill"
        case .info: "circle"
        case .warning: "circle.fill"
        case .bad: "circle.fill"
        case .neutral: "circle"
        }
    }

    var color: Color {
        switch self {
        case .ok: .green
        case .info: .secondary
        case .warning: .orange
        case .bad: .red
        case .neutral: .secondary
        }
    }
}

struct StatusAction {
    let label: String
    var isProminent = false
    var role: ButtonRole?
    var help: String?
    var isEnabled = true
    var startsGroup = false
    let perform: () -> Void
}

enum StatusMetrics {
    static let symbolWidth: CGFloat = 10
    static let symbolSpacing: CGFloat = 8
    static var textInset: CGFloat { symbolWidth + symbolSpacing }
}

struct StatusRow: View {

    let title: String
    var value: String?

    var tone: StatusTone?
    var detail: String?
    var trailing: String?
    var secondaryAction: StatusAction?
    var action: StatusAction?
    var menu: [StatusAction] = []
    // Shows the menu as a labelled button, for a row whose only action is choosing from it
    var menuLabel: String?
    var toggle: Binding<Bool>?

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: StatusMetrics.symbolSpacing) {
                if let tone {
                    StatusToneMark(tone: tone) // fork: Parchment's square or upstream's dot, Fork/ParchmentTheme.swift [Claude Opus 5.5, 2026-12-12]
                        .frame(width: StatusMetrics.symbolWidth)
                        .accessibilityHidden(true)
                } else {
                    Color.clear.frame(width: StatusMetrics.symbolWidth, height: 1)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    if let value {
                        Text(value)
                            .foregroundStyle(StatusSecondaryStyle()) // fork: dark ink under Parchment [Claude Opus 5.5, 2026-12-12]
                    }
                    if let detail {
                        Text(detail)
                            .font(.callout)
                            .foregroundStyle(StatusSecondaryStyle()) // fork: dark ink under Parchment [Claude Opus 5.5, 2026-12-12]
                            .textSelection(.enabled)
                    }
                }
            }

            if secondaryAction != nil || action != nil || !menu.isEmpty || toggle != nil || trailing != nil {
                Spacer(minLength: 12)
            }
            if let trailing {
                Text(trailing)
                    .monospacedDigit()
                    .foregroundStyle(StatusSecondaryStyle()) // fork: dark ink under Parchment [Claude Opus 5.5, 2026-12-12]
                    .multilineTextAlignment(.trailing)
                    .padding(.trailing, action == nil && menu.isEmpty ? 0 : 8)
            }
            if let toggle {
                Toggle(title, isOn: toggle)
                    .toggleStyle(StatusToggleStyle()) // fork: .switch unless Parchment [Claude Opus 5.5, 2026-12-12]
                    .labelsHidden()
            }
            if let secondaryAction {
                button(secondaryAction)
                    .disabled(!secondaryAction.isEnabled)
                    .help(secondaryAction.help ?? "")
                    .accessibilityLabel("\(secondaryAction.label), \(title)")
                    .padding(.trailing, 8)
            }
            if let action {
                button(action)
                    .disabled(!action.isEnabled)
                    .help(action.help ?? "")
                    .accessibilityLabel("\(action.label), \(title)")
            }
            if !menu.isEmpty {
                Menu {
                    menuItems(menu, hidingUnavailable: false)
                } label: {
                    if let menuLabel {
                        Text(menuLabel)
                    } else {
                        Label("More", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                    }
                }
                .menuStyle(.button)
                .buttonStyle(StatusButtonStyle()) // fork: .bordered unless Parchment [Claude Opus 5.5, 2026-12-12]
                .menuIndicator(menuLabel == nil ? .hidden : .automatic)
                .fixedSize()
                .help(menuLabel == nil ? String(localized: "More actions") : "")
                .accessibilityLabel(menuLabel.map { Text("\($0), \(title)") } ?? Text("More actions, \(title)"))
                .padding(.leading, action == nil ? 0 : 8)
            }
        }
        .accessibilityElement(children: .combine)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .contextMenu {
            menuItems([action, secondaryAction].compactMap { $0 } + menu, hidingUnavailable: true)
        }
        .modifier(StatusRowChrome()) // fork: a paper box under Parchment [Claude Opus 5.5, 2026-12-12]
    }

    @ViewBuilder
    private func menuItems(_ items: [StatusAction], hidingUnavailable: Bool) -> some View {
        let shown = hidingUnavailable ? items.filter(\.isEnabled) : items
        ForEach(Array(shown.enumerated()), id: \.offset) { index, item in
            if item.startsGroup && index > 0 { Divider() }
            Button(item.label, role: item.role, action: item.perform)
                .disabled(!item.isEnabled)
        }
    }

    @ViewBuilder
    private func button(_ action: StatusAction) -> some View {
        if action.isProminent {
            Button(action.label, role: action.role, action: action.perform)
                .buttonStyle(StatusButtonStyle(prominent: true)) // fork [Claude Opus 5.5, 2026-12-12]
        } else {
            Button(action.label, role: action.role, action: action.perform)
                .buttonStyle(StatusButtonStyle()) // fork [Claude Opus 5.5, 2026-12-12]
        }
    }
}

struct StatusView: View {
    @Environment(SystemStatus.self) private var status
    @Environment(PrefixesModel.self) private var prefixes
    @State private var licenceSheet: HighballLicenceSheet.Mode?
    @State private var reinstall = ReinstallGate() // fork: asks before any Reinstall, Fork/ReinstallConfirm.swift [Claude Sonnet 5.5, 2026-12-23]
    // fork: which part the Parchment layout shows; .all is upstream's full list (Fork/ParchmentStatus.swift) [Claude Opus 5.5, 2026-12-12]
    var part: StatusPart = .all

    init(part: StatusPart = .all) { self.part = part }

    private static let updateBlockPrompt =
        String(localized: "Steam client updates may break Rosetta-ish. If you don't want to wait for Rosetta-ish to be updated to be compatible with future Steam versions at the cost of not getting updates to the Steam client, you can stop the Steam client from updating itself.")

    var body: some View {
        Group {
            if let snapshot = status.snapshot {
                statusForm(snapshot)
            } else {
                ProgressView("Checking")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Status")
        .toolbar {
            if #available(macOS 26.1, *) {
                ToolbarItem(placement: .primaryAction) { refreshButton }
                    .visibilityPriority(.high)
            } else {
                ToolbarItem(placement: .primaryAction) { refreshButton }
            }
        }
        .sheet(item: $licenceSheet) { mode in
            HighballLicenceSheet(mode: mode, licence: Self.d3dmetalLicence) { choice in
                switch mode {
                case .download:
                    // fork: the engine is always downloaded without D3DMetal's licence; the import accepts it, see Fork/HighballD3DMetal.swift [Claude Sonnet 5.5, 2026-12-23]
                    Task { await status.downloadHighballEngine(acceptD3DMetal: false) }
                case .enable(let engine):
                    if choice == .accept { Task { await status.enableD3DMetal(engine) } }
                }
            }
        }
        .confirmationDialog(
            String(localized: "Block Steam client updates?"),
            isPresented: asking(.blockUpdates),
            titleVisibility: .visible
        ) {
            Button("Block Updates", role: .destructive) {
                Task { await status.setUpdateBlock(true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.updateBlockPrompt)
        }
        .confirmationDialog(
            String(localized: "Replace Steam with Valve's bundle?"),
            isPresented: asking(.replaceSteam),
            titleVisibility: .visible
        ) {
            Button("Replace Steam", role: .destructive) {
                Task { await status.repairSteam() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                String(localized: "This will restore Steam itself to its original state but does not remove the support components used by Rosetta-ish.")
            )
        }
        .confirmationDialog(
            status.pendingRemoval.map {
                String(localized: "Remove the \(SupportedRunners.displayVersion(forID: $0)) copy?")
            } ?? "",
            isPresented: asking(.removeBuild),
            titleVisibility: .visible
        ) {
            Button("Remove Copy", role: .destructive) {
                Task { await status.removePendingBuild() }
            }
            Button("Cancel", role: .cancel) { status.cancelBuildRemoval() }
        } message: {
            Text("CrossOver itself is not removed.")
        }
        .confirmationDialog(
            String(localized: "Remove everything Rosetta-ish has created?"),
            isPresented: asking(.removeEverything),
            titleVisibility: .visible
        ) {
            Button("Remove Everything", role: .destructive) {
                Task { await status.removeEverything() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Uninstall.confirmation())
        }
        .confirmationDialog(
            CrossOverLicense.notActivatedTitle,
            isPresented: asking(.installUnlicensed),
            titleVisibility: .visible
        ) {
            Button("Continue Anyway") {
                Task { await status.installIntoSteam() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                CrossOverLicense.notActivatedAdvice
                    + String(localized: " Rosetta-ish can be deployed, but the CrossOver compatibility tool cannot be installed without a valid license.")
            )
        }
        .task { if status.snapshot == nil { await status.refresh() } }
        .reinstallConfirmation(reinstall) // fork [Claude Sonnet 5.5, 2026-12-23]
        .confirmationDialog(
            CrossOverLicense.notActivatedTitle,
            isPresented: asking(.toolUnlicensed),
            titleVisibility: .visible
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(CrossOverLicense.notActivatedAdvice)
        }
    }

    private func asking(_ confirmation: SystemStatus.Confirmation) -> Binding<Bool> {
        Binding(
            get: { status.pendingConfirmation == confirmation },
            set: { shown in
                if !shown, status.pendingConfirmation == confirmation {
                    status.pendingConfirmation = nil
                }
            }
        )
    }

    private func statusForm(_ snapshot: StatusSnapshot) -> some View {
        ScrollViewReader { proxy in
            form(snapshot)
                .onChange(of: status.highlightedRow) { _, row in
                    guard let row else { return }
                    withAnimation { proxy.scrollTo(row, anchor: .center) }
                }
        }
    }

    private func form(_ snapshot: StatusSnapshot) -> some View {
        StatusContainer(part: part) { // fork: upstream's grouped Form for .all, a plain list for one part [Claude Opus 5.5, 2026-12-12]
            if let failure = status.failure {
                StatusRow(
                    title: String(localized: "Failed"),
                    value: failure,
                    tone: .bad,
                    action: status.failureRemedy?.settingsPane.map { pane in
                        StatusAction(label: Remedy.settingsButton) {
                            Remedy.openSettings(pane)
                        }
                    }
                )
            } else if let outcome = status.outcome {
                StatusRow(title: String(localized: "Done"), value: outcome, tone: .ok)
            }

            if let failure = status.templateCleanupFailure {
                StatusRow(title: String(localized: "Template cleanup incomplete"), value: failure, tone: .warning)
            }

            if let activity = status.activity {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(activity)
                        .foregroundStyle(StatusSecondaryStyle()) // fork: dark ink under Parchment [Claude Opus 5.5, 2026-12-12]
                }
            }

            if snapshot.rosettaMissing {
                StatusRow(
                    title: String(localized: "Rosetta 2 is not installed"),
                    value: String(localized: "Highball engines and CrossOver under Rosetta need it to run Windows games, so they fail to start without it. Install it in Terminal with: \(Rosetta.installCommand)"),
                    tone: .warning,
                    action: StatusAction(label: String(localized: "Copy Command")) { Rosetta.copyInstallCommand() }
                )
            }

            if part.includes(.steam) || part.includes(.troubleshooting) { // fork [Claude Opus 5.5, 2026-12-12]
            Section("Steam") {
                if part.includes(.steam) { // fork [Claude Opus 5.5, 2026-12-12]
                StatusRow(
                    title: String(localized: "Location"),
                    value: SupportPaths.Steam.app.path(percentEncoded: false),
                    action: StatusAction(
                        label: String(localized: "Choose\u{2026}"),
                        help: String(localized: "Use a copy of Steam from another folder or drive."),
                        isEnabled: status.isIdle
                    ) { Task { await status.chooseSteam() } }
                )
                steamRow(snapshot.steam, payload: snapshot.payload)
                if snapshot.steamRunning {
                    StatusRow(
                        title: String(localized: "Steam is running"),
                        value: String(localized: "Close Steam before continuing."),
                        tone: .info
                    )
                }
                updateBlockRow(snapshot.updateBlocked)
                StatusRow(
                    title: String(localized: "Enable support for Rumble/Haptics when using Steam Input"),
                    toggle: rumble
                )
                .disabled(!status.isIdle)
                StatusRow(
                    title: String(localized: "Reset Steam's macOS Privacy & Security permissions (Needed for Steam Input/Remote Play)"),
                    action: StatusAction(
                        label: String(localized: "Reset"),
                        isEnabled: status.isIdle
                    ) { Task { await status.resetSteamPermissions() } }
                )
                }
                if part.includes(.troubleshooting) { // fork [Claude Opus 5.5, 2026-12-12]
                StatusRow(
                    title: String(localized: "Repair Steam"),
                    value: String(localized: "Restore Steam to its original state."),
                    action: StatusAction(
                        label: String(localized: "Repair"),
                        role: .destructive,
                        isEnabled: status.isIdle
                    ) { status.pendingConfirmation = .replaceSteam }
                )
                StatusRow(
                    title: String(localized: "Remove Everything"),
                    value: String(localized: "Remove Rosetta-ish and restore Steam to its original state."),
                    action: StatusAction(
                        label: String(localized: "Remove"),
                        role: .destructive,
                        isEnabled: status.isIdle
                    ) { status.pendingConfirmation = .removeEverything }
                )
                }
            }
            }

            if part.includes(.crossOver) { // fork [Claude Opus 5.5, 2026-12-12]
            Section {
                crossOverSection(snapshot)
            } header: {
                Text("CrossOver")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Buying CrossOver supports future Wine development: CodeWeavers does much of the Wine work every engine builds on, Highball's included.")
                        .foregroundStyle(StatusSecondaryStyle()) // fork: dark ink under Parchment [Claude Opus 5.5, 2026-12-12]
                    HStack {
                        Link("CrossOver at CodeWeavers", destination: ProjectLinks.crossOver)
                        Spacer()
                        Button("Add CrossOver\u{2026}") { Task { await status.addCrossOver() } }
                            .disabled(!status.isIdle)
                            .help("Add a copy of CrossOver from another folder.")
                    }
                }
            }

            }

            if part.includes(.highball) { // fork [Claude Opus 5.5, 2026-12-12]
            Section {
                highballSection(snapshot)
            } header: {
                Text("Highball (free)")
            }
            }

            if part.includes(.metalSharp) { MetalSharpSection(snapshot: snapshot) } // fork: Fork/ForkStatus.swift [Claude Opus 5.5, 2026-12-11]
            if part.includes(.whisky) { WhiskySection(snapshot: snapshot) } // fork: Fork/ForkStatus.swift [Claude Sonnet 5.5, 2026-12-12]
            if part.includesAddons { ForkAddonsSection(only: part.addon) } // fork: Fork/ForkStatus.swift [Claude Opus 5.5, 2026-12-12]

            if part.includes(.troubleshooting) { componentsSection(snapshot.payload) } // fork [Claude Opus 5.5, 2026-12-12]
            if part.includes(.troubleshooting) { CloneDedupSection() } // fork: share identical files, Fork/CloneDedupStatus.swift [Claude Opus 5.5, 2026-12-12]

            if part.includes(.about) { // fork [Claude Opus 5.5, 2026-12-12]
            ForkCreditsSection() // fork: the fork's credit above upstream's thanks, Fork/ForkCreditsSection.swift [Claude Opus 5.5, 2026-12-13]
            Section("Thanks") {
                Text("Proton-ish is a fork of NotProtonNot/NotProton and runs games with Highball's engine. Thank you both.")
                HStack(spacing: 16) {
                    Link("NotProtonNot/NotProton on GitHub", destination: ProjectLinks.notProton)
                    Link("gauthierpiarrette/highball on GitHub", destination: ProjectLinks.highball)
                }
            }
            }
        }
    }

    private var refreshButton: some View {
        Button("Refresh", systemImage: "arrow.clockwise") {
            Task { await status.refresh() }
        }
        .disabled(!status.isIdle)
    }

    private func installAction(prominent: Bool, label: String = String(localized: "Install")) -> StatusAction {
        StatusAction(
            label: label,
            isProminent: prominent,
            help: String(localized: "Install Rosetta-ish into Steam."),
            isEnabled: status.canInstall
        ) {
            Task { await status.requestInstall() }
        }
    }

    @ViewBuilder
    private func steamRow(_ deployment: SteamDeployment, payload: PayloadState) -> some View {
        switch deployment {
        case .notInstalled:
            if let content = status.snapshot?.installContent, content.blocksInstallation {
                installedContentRow(content, deployment: deployment, payload: payload)
            } else {
                deploymentRow(deployment, payload: payload)
            }
        case .installed, .outdated:
            if let content = status.snapshot?.installContent, content != .unchecked {
                installedContentRow(content, deployment: deployment, payload: payload)
            } else {
                deploymentRow(deployment, payload: payload)
            }
        default:
            deploymentRow(deployment, payload: payload)
        }
    }

    @ViewBuilder
    private func installedContentRow(_ content: DeploymentContent.Status, deployment: SteamDeployment, payload: PayloadState) -> some View {
        switch content {
        case .unchecked, .current:
            let version: String? = switch deployment {
            case .installed(let version): version
            case .outdated(let deployed, _): deployed
            default: nil
            }
            deploymentRow(.installed(version: version), payload: payload)
        case .newerInstalled:
            StatusRow(title: "Rosetta-ish", value: String(localized: "A newer build is installed."), tone: .neutral,
                      detail: String(localized: "Use the newer Rosetta-ish app to update or repair the installed files."))
        case .unavailable(let reason):
            StatusRow(title: "Rosetta-ish", value: String(localized: "Could not check installed files."), tone: .warning, detail: reason)
        case .update(let files):
            StatusRow(title: "Rosetta-ish", value: String(localized: "Update available."), tone: .warning,
                      detail: String(localized: "This app includes newer files than those installed for Steam."),
                      action: installAction(prominent: true, label: String(localized: "Update")))
                .help(files.joined(separator: "\n"))
        case .repair(let files):
            StatusRow(title: "Rosetta-ish", value: String(localized: "Installed files differ from this build."), tone: .warning,
                      detail: String(localized: "Restore the files included with this app."),
                      action: installAction(prominent: true, label: String(localized: "Repair")))
                .help(files.joined(separator: "\n"))
        case .unrecorded(let files):
            StatusRow(title: "Rosetta-ish", value: String(localized: "Update available."), tone: .warning,
                      detail: String(localized: "This app includes updated files for Steam."),
                      action: installAction(prominent: true, label: String(localized: "Update")))
                .help(files.joined(separator: "\n"))
        }
    }

    @ViewBuilder
    private func deploymentRow(_ deployment: SteamDeployment, payload: PayloadState) -> some View {
        switch deployment {
        case .steamMissing:
            StatusRow(title: "Rosetta-ish", value: String(localized: "Steam not found."), tone: .bad,
                      // fork: says what to do next [Claude Opus 5.6, 2026-12-22]
                      detail: String(localized: "Install Steam for Mac from store.steampowered.com and open it once. If Steam is in another folder, choose it above."))
        case .notInstalled:
            StatusRow(
                title: "Rosetta-ish",
                value: String(localized: "Not installed."),
                tone: .neutral,
                action: installAction(prominent: true)
            )
        case .installed(let version):
            if payload.isSteamComplete {
                StatusRow(
                    title: "Rosetta-ish",
                    value: String(localized: "Installed") + (version.map { " (\($0))" } ?? ""),
                    tone: .ok,
                    // fork: the Reinstall button where Install normally sits; it asks first, see Fork/ReinstallConfirm.swift
                    // [Claude Sonnet 5.5, 2026-12-23]
                    action: reinstall.action(label: String(localized: "Reinstall"), help: String(localized: "Install Rosetta-ish into Steam."),
                                             isEnabled: status.canInstall, asks: true, prompt: ReinstallText.rosettaish) {
                        Task { await status.requestInstall() }
                    }
                )
            } else {
                StatusRow(
                    title: "Rosetta-ish",
                    value: String(localized: "Steam integration needs repair."),
                    tone: .warning,
                    detail: steamRepairDetail(payload),
                    action: installAction(prominent: true)
                )
            }
        case .outdated(_, let bundled):
            StatusRow(
                title: "Rosetta-ish",
                value: String(localized: "Update available (\(bundled))."),
                tone: .warning,
                action: installAction(prominent: true)
            )
        case .foreign:
            StatusRow(
                title: "Rosetta-ish",
                value: String(localized: "Another dylib is present."),
                tone: .warning,
                detail: String(localized: "Repair your Steam install before installing Rosetta-ish.")
            )
        }
    }

    private func updateBlockRow(_ blocked: Bool) -> some View {
        StatusRow(
            title: String(localized: "Block Steam client updates"),
            value: blocked
                ? String(localized: "The Steam client will not update itself.")
                : String(localized: "A Steam client update may break Rosetta-ish."),
            toggle: blockUpdates
        )
        .disabled(!status.isIdle)
        .help("Steam client updates may break Rosetta-ish.")
    }

    private var rumble: Binding<Bool> {
        Binding(
            get: { status.snapshot?.rumbleEnabled ?? true },
            set: { wanted in Task { await status.setRumble(wanted) } }
        )
    }

    private var blockUpdates: Binding<Bool> {
        Binding(
            get: { status.snapshot?.updateBlocked ?? false },
            set: { wanted in
                if wanted {
                    status.pendingConfirmation = .blockUpdates
                } else {
                    Task { await status.setUpdateBlock(false) }
                }
            }
        )
    }

    @ViewBuilder
    private func crossOverSection(_ snapshot: StatusSnapshot) -> some View {
        let rows = status.crossOverRows
        if rows.isEmpty {
            StatusRow(
                title: "CrossOver",
                value: String(localized: "Not found. Supported: \(SupportedRunners.crossOverVersionList)."),
                tone: .bad
            )
        }
        let tools = SupportedRunners.tools(for: snapshot.installedRunners)
        ForEach(rows) { row in
            StatusRow(
                title: row.title,
                value: crossOverValue(row),
                tone: crossOverTone(row),
                detail: crossOverDetail(row, tools: tools),
                trailing: row.copy == .ready ? buildSize(row.buildID) : nil,
                action: crossOverAction(row, prominent: snapshot.runner == .none),
                menu: crossOverMenu(row)
            )
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(0.2))
                    .padding(-6)
                    .opacity(status.highlightedRow == row.id ? 1 : 0)
            }
            .animation(.easeInOut(duration: 0.3), value: status.highlightedRow == row.id)
            .id(row.id)
            MacOSWarningRow(build: row.build) // fork: macOS range warning, Fork/MacOSSupport.swift [Claude Sonnet 5.5, 2026-12-13]
        }
        if case .ready = snapshot.runner, !snapshot.payload.missing(origin: .patched).isEmpty {
            StatusRow(
                title: String(localized: "Compatibility Tool"),
                value: String(localized: "Patched components are missing."),
                tone: .warning,
                action: StatusAction(
                    label: String(localized: "Repair"),
                    isProminent: true,
                    help: String(localized: "Set up the compatibility tool again."),
                    isEnabled: status.canInstall && status.setupSource != nil
                ) { Task { await status.requestCompatibilityTool() } }
            )
        }
    }

    private static var d3dmetalLicence: String {
        (try? InstallPayload.locate()).map(HighballInstaller.licenceText(in:)) ?? ""
    }

    private static var engineDownloadBytes: Int64 {
        guard let payload = try? InstallPayload.locate(), let build = HighballInstaller.build else { return 0 }
        return HighballInstaller.downloadBytes(manifest: HighballInstaller.manifest(in: payload, build: build))
    }

    @ViewBuilder
    private func highballSection(_ snapshot: StatusSnapshot) -> some View {
        if let build = HighballInstaller.build, !snapshot.highball.contains(where: { $0.id == build.bundleVersion }) {
            StatusRow(
                title: String(localized: "Highball engine"),
                value: snapshot.highball.contains(where: \.isUsable)
                    ? String(localized: "Newer than the engine you have set up. Rosetta-ish can download it; games keep their engine until you pick the new one.")
                    : String(localized: "Not installed. Rosetta-ish can download it; the Highball app is not needed."),
                tone: .info,
                detail: build.bundleVersion,
                action: StatusAction(
                    label: String(localized: "Download\u{2026}"),
                    isProminent: true,
                    isEnabled: status.canInstall
                ) { licenceSheet = .download(bytes: Self.engineDownloadBytes) }
            )
            MacOSWarningRow(build: build) // fork: macOS range warning, Fork/MacOSSupport.swift [Claude Sonnet 5.5, 2026-12-13]
        }
        ForEach(snapshot.highball) { engine in
            highballRow(engine, snapshot: snapshot)
            if case .supported(let build) = engine.support { MacOSWarningRow(build: build) } // fork [Claude Sonnet 5.5, 2026-12-13]
        }
        ForEach(SystemStatus.highballOrphans(snapshot.orphanedRunners), id: \.self) { build in
            StatusRow(
                title: build,
                value: String(localized: "No longer supported"),
                tone: .neutral,
                trailing: buildSize(build),
                action: removeCopyAction(build, label: String(localized: "Remove\u{2026}"))
            )
        }
        if let notice = SystemStatus.highballNotice(engines: snapshot.highball) {
            StatusRow(title: String(localized: "Compatibility Tool"), value: notice, tone: .warning)
        }
        if snapshot.installedRunners.contains(where: { $0.runtime == .highball }) {
            defaultToolRow(snapshot)
            otherEngineFixesRow(snapshot)
            reportGameRow
        }
    }

    // The games come from the Prefixes model, loaded here when the Prefixes pane has not been opened yet
    private var reportGameRow: some View {
        let games = prefixes.reportablePrefixes
        return StatusRow(
            title: String(localized: "Report a Game"),
            value: games.isEmpty
                ? String(localized: "Once you have played a game on a Highball engine, you can tell highball-db how it ran from here.")
                : String(localized: "Tell highball-db how a game ran on a Highball engine. The report opens in your browser with the game, engine and your Mac filled in, for you to rate and submit."),
            menu: games.map { game in StatusAction(label: game.title) { prefixes.sendGameReport(for: game) } },
            menuLabel: String(localized: "Report to highball-db…")
        )
        .task { if !prefixes.hasLoaded && !prefixes.isLoading { await prefixes.load() } }
    }

    private func otherEngineFixesRow(_ snapshot: StatusSnapshot) -> some View {
        StatusRow(
            title: String(localized: "Apply game fixes verified on other engines"),
            value: snapshot.otherEngineFixes
                ? String(localized: "Fixes highball-db verified on another Wine engine apply too. One game can opt out with the launch option PROTONISH_RECIPE_OTHER_ENGINES=0.")
                : String(localized: "Only fixes verified on this Wine engine apply. One game can opt in with the launch option PROTONISH_RECIPE_OTHER_ENGINES=1."),
            toggle: Binding(
                get: { snapshot.otherEngineFixes },
                set: { wanted in Task { await status.setOtherEngineFixes(on: wanted) } }
            )
        )
        .disabled(!status.isIdle)
    }

    private func defaultToolRow(_ snapshot: StatusSnapshot) -> some View {
        let request = snapshot.defaultToolRequest ?? ""
        let requested = !request.isEmpty
        let value: String = if requested, snapshot.steamLiveDefaultTool == request {
            String(localized: "Windows games without their own choice run through \(DefaultTool.display(of: request)).")
        } else if requested {
            String(localized: "Windows games without their own choice run through \(DefaultTool.display(of: request)). Applies when Steam starts.")
        } else if let current = snapshot.steamDefaultTool, !current.isEmpty, !DefaultTool.isOurs(current) {
            String(localized: "Steam's default is \(current). Turn on to use Highball instead.")
        } else {
            String(localized: "Each game needs Highball chosen under Properties → Compatibility.")
        }
        return StatusRow(
            title: String(localized: "Use Highball for all Windows games"),
            value: value,
            toggle: Binding(
                get: { requested },
                set: { wanted in Task { await status.setDefaultTool(on: wanted) } }
            )
        )
        .disabled(!status.isIdle)
    }

    private func highballRow(_ engine: HighballEngine, snapshot: StatusSnapshot) -> StatusRow {
        guard case .supported(let build) = engine.support else {
            return StatusRow(title: engine.displayName, value: String(localized: "Not supported yet"),
                             tone: .neutral, detail: engine.id)
        }
        let copy = SystemStatus.highballCopy(build.id, installed: snapshot.installedRunners, runner: snapshot.runner)
        let role = EngineGuidance.role(build: build, newest: HighballInstaller.build,
                                       request: snapshot.defaultToolRequest, steamDefault: snapshot.steamLiveDefaultTool)
        let value: String = switch copy {
        case .notSetUp: Self.notSetUpValue(role)
        case .ready: Self.readyValue(role)
        case .needsRepair: String(localized: "Patched components are missing.")
        }
        let tone: StatusTone = switch copy {
        case .notSetUp: .info
        case .ready: .ok
        case .needsRepair: .warning
        }
        let label: String = switch copy {
        case .notSetUp: String(localized: "Set Up")
        case .ready: String(localized: "Reinstall")
        case .needsRepair: String(localized: "Repair")
        }
        return StatusRow(
            title: engine.displayName,
            value: value,
            tone: tone,
            detail: engine.id,
            trailing: copy == .notSetUp ? nil : buildSize(build.id),
            // fork: a Reinstall asks first; Set Up and Repair start at once as before, Fork/ReinstallConfirm.swift [Claude Sonnet 5.5, 2026-12-23]
            action: reinstall.action(label: label, isProminent: copy != .ready, isEnabled: status.canInstall, asks: copy == .ready,
                                     prompt: { ReinstallText.highball(name: engine.displayName) }) {
                Task { await status.setUpHighball(engine, replacingExisting: copy == .ready) }
            },
            menu: (engine.d3dmetalAccepted || !HighballD3DMetal.offersEnable ? [] : [StatusAction( // fork: Enable D3DMetal is hidden, see Fork/HighballD3DMetal.swift [Claude Sonnet 5.5, 2026-12-23]
                label: String(localized: "Enable D3DMetal\u{2026}"),
                help: String(localized: "Accept Apple's licence so games can use D3DMetal."),
                isEnabled: status.canInstall
            ) { licenceSheet = .enable(engine) }])
                + (copy == .notSetUp ? [] : [removeCopyAction(build.id, label: String(localized: "Remove Copy\u{2026}"))])
        )
    }

    private static func readyValue(_ role: EngineGuidance.Role) -> String {
        switch role {
        case .steamDefault: String(localized: "Ready. Steam's default for Windows games.")
        case .pendingDefault: String(localized: "Ready. Steam's default for Windows games once Steam starts again.")
        case .newest: String(localized: "Ready. Newest engine; pick it per game under Properties → Compatibility.")
        case .plain: String(localized: "Ready")
        }
    }

    private static func notSetUpValue(_ role: EngineGuidance.Role) -> String {
        role == .newest
            ? String(localized: "Not set up. Newest supported engine; recommended.")
            : String(localized: "Not set up")
    }

    private func crossOverValue(_ row: CrossOverRow) -> String {
        if let version = row.unsupportedVersion {
            return String(localized: "Version \(version) not supported (supported: \(SupportedRunners.crossOverVersionList))")
        }
        let build = String(localized: "Build \(SupportedRunners.displayVersion(forID: row.buildID))")
        switch row.copy {
        case .ready: return build
        case .none: return build + (row.licensed == false ? String(localized: ", not set up or activated") : String(localized: ", not set up"))
        case .unpatched: return build + String(localized: ", not patched")
        case .damaged: return build + String(localized: ", copy damaged")
        case .unsupported: return build + String(localized: ", not supported")
        }
    }

    private func crossOverTone(_ row: CrossOverRow) -> StatusTone {
        if row.unsupportedVersion != nil { return .neutral }
        switch row.copy {
        case .none: return row.licensed == false ? .warning : .neutral
        case .ready: return .ok
        case .unpatched, .damaged, .unsupported: return .warning
        }
    }

    private func crossOverDetail(_ row: CrossOverRow, tools: [InstalledTool]) -> String? {
        var lines: [String] = []
        if row.copy == .ready || row.copy == .unpatched {
            let names = tools.filter { $0.build == row.buildID }.map(\.display)
            lines.append(contentsOf: names)
        }
        if row.copy == .none, row.licensed == false { lines.append("\(String(localized: "Open CrossOver to activate it.")) \(CrossOverLicense.trialUnsupported)") }
        if let install = row.install {
            var path = install.bundle.path(percentEncoded: false)
            if path.count > 1, path.hasSuffix("/") { path.removeLast() }
            lines.append(path)
        } else if row.copy != .unsupported {
            lines.append(String(localized: "CrossOver app not found."))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private func crossOverAction(_ row: CrossOverRow, prominent: Bool) -> StatusAction? {
        let install = row.install
        switch row.copy {
        case .none where row.canSetUp:
            return StatusAction(
                label: String(localized: "Set Up"),
                isProminent: prominent,
                help: String(localized: "Copy \(row.title) and set up its compatibility tool."),
                isEnabled: status.canInstall
            ) { Task { await status.requestCompatibilityTool(from: install) } }
        case .unpatched where row.canSetUp, .damaged where row.canSetUp:
            return StatusAction(
                label: String(localized: "Repair"),
                isProminent: true,
                help: String(localized: "Copy \(row.title) again."),
                isEnabled: status.canInstall
            ) { Task { await status.requestCompatibilityTool(from: install) } }
        case .unsupported:
            return removeCopyAction(row.buildID, label: String(localized: "Remove\u{2026}"))
        default:
            return nil
        }
    }

    private func crossOverMenu(_ row: CrossOverRow) -> [StatusAction] {
        var items: [StatusAction] = []
        let install = row.install
        if row.copy == .ready {
            // fork: asks first, Fork/ReinstallConfirm.swift [Claude Sonnet 5.5, 2026-12-23]
            items.append(reinstall.action(label: String(localized: "Reinstall"), help: String(localized: "Copy \(row.title) again."),
                                          isEnabled: status.canInstall && row.canSetUp, asks: true,
                                          prompt: { ReinstallText.crossOver(name: row.title) }) {
                Task { await status.requestCompatibilityTool(from: install, replacingExisting: true) }
            })
        }
        let shown = install?.bundle
            ?? (row.copy == .none ? nil : SupportPaths.runnerRoot(forBuild: row.buildID))
        if let shown {
            items.append(StatusAction(label: String(localized: "Show in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([shown])
            })
        }
        if [.ready, .unpatched, .damaged].contains(row.copy) {
            var remove = removeCopyAction(row.buildID, label: String(localized: "Remove Copy\u{2026}"))
            remove.startsGroup = true
            items.append(remove)
        }
        if let install, row.isManual {
            items.append(StatusAction(
                label: String(localized: "Remove from List"),
                isEnabled: status.isIdle,
                startsGroup: !items.contains(where: \.startsGroup)
            ) { Task { await status.removeFromList(install) } })
        }
        return items
    }

    private func buildSize(_ build: String) -> String? {
        guard let runner = status.runnerSizes[build] else { return nil }
        let flavors = SupportedRunners.build(id: build)?.tools.map(\.flavor) ?? []
        return Self.sizeText(runner: runner, templates: status.templateSizes[build] ?? [:], flavors: flavors)
    }

    nonisolated static func sizeText(runner: Int64, templates: [CompatTool.Flavor: Int64], flavors: [CompatTool.Flavor]) -> String {
        let lines: [String]
        if flavors.count > 1 {
            lines = flavors.compactMap { flavor in
                guard let bytes = templates[flavor], bytes > 0 else { return nil }
                return String(localized: "\(flavor.name) templates \(bytes.formatted(.byteCount(style: .file)))")
            }
        } else {
            let bytes = templates.values.reduce(0, +)
            lines = bytes > 0 ? [String(localized: "Templates \(bytes.formatted(.byteCount(style: .file)))")] : []
        }
        return ([String(localized: "Runner \(runner.formatted(.byteCount(style: .file)))")] + lines).joined(separator: "\n")
    }

    private func removeCopyAction(_ build: String, label: String) -> StatusAction {
        StatusAction(
            label: label,
            role: .destructive,
            help: String(localized: "Delete Rosetta-ish's copy of this build."),
            isEnabled: status.canInstall
        ) {
            status.requestBuildRemoval(build)
        }
    }

    private func steamRepairDetail(_ payload: PayloadState) -> String {
        if let problem = payload.manifestProblem { return problem }
        var names = payload.missingSteamFiles
        if payload.signatureDatabase == nil { names.append(String(localized: "Signature database")) }
        return String(localized: "Missing: \(names.joined(separator: ", ")). Install to restore these files for your macOS user.")
    }

    private func fetchAction() -> StatusAction {
        StatusAction(
            label: String(localized: "Fetch Valve Binaries"),
            isProminent: true,
            help: String(localized: "Download missing Valve binaries."),
            isEnabled: status.canInstall
        ) { Task { await status.fetchValveBinaries() } }
    }

    @ViewBuilder
    private func componentsSection(_ payload: PayloadState) -> some View {
        if let problem = payload.manifestProblem {
            Section("Rosetta-ish Components") {
                StatusRow(title: String(localized: "Components"), value: String(localized: "Component list unreadable."), tone: .bad, detail: problem)
            }
        } else if payload.isComplete {
            Section("Rosetta-ish Components") {
                StatusRow(
                    title: String(localized: "Components"), value: String(localized: "Ready."), tone: .ok,
                    trailing: status.bridgeCopyBytes > 0
                        ? String(localized: "Copies on other drives \(status.bridgeCopyBytes.formatted(.byteCount(style: .file)))") : nil
                )
            }
        } else if payload.isEmpty {
            Section("Rosetta-ish Components") {
                StatusRow(title: String(localized: "Components"), value: String(localized: "Not yet deployed."), tone: .neutral)
            }
        } else {
            Section("Rosetta-ish Components") {
                if !payload.missing.isEmpty || !payload.missingHelpers.isEmpty {
                    let names = (payload.missing.map(\.path) + payload.missingHelpers).joined(separator: ", ")
                    StatusRow(
                        title: String(localized: "Missing."),
                        value: names,
                        tone: .bad,
                        action: payload.missing.contains(where: { $0.origin.isFetchable })
                            ? fetchAction() : nil
                    )
                }
                if payload.signatureDatabase == nil {
                    StatusRow(title: String(localized: "Signature database"), value: String(localized: "Missing."), tone: .bad)
                }
            }
        }
    }
}
