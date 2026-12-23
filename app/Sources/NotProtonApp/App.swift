// Self-explanatory

import SwiftUI

struct NotProtonApp: App {

    private let ownBundleID: Void = OwnBundleID.copyOldSettingsOnce() // fork: first, before any setting is read [Claude Opus 5.5, 2026-12-13]
    @State private var status = SystemStatus()
    @State private var prefixes = PrefixesModel()
    @State private var plugins = PluginsModel()
    @State private var pane: Pane = .status
    @State private var menuReinstall = ReinstallGate() // fork: the question for Cmd-I, Fork/ReinstallConfirm.swift [Claude Opus 5.6, 2026-12-23]
    @State private var showsFundingNotice = FundingNotice.isDue()
    private let updater = AppUpdater()

    init() {
        AppLog.start()
        if let executable = Bundle.main.executableURL {
            RebuildPrefixCommand.refreshExecutableRecord(executable, in: SupportPaths.support)
        }
        // fork: the switches and Wine variants the launch script reads. Why at every start: they were written only when an
        // add-on's page was opened, and until then Whisky ignored the Graphics choice in Steam and games ran on Wine's
        // own slow Direct3D. [Claude Opus 5.6, 2026-12-23]
        ForkPlugins.write()
    }

    var body: some Scene {
        Window("Rosetta-ish", id: "main") {
            ParchmentRootView(pane: $pane) // fork: the Parchment layout, Fork/ParchmentRootView.swift; upstream used RootView [Claude Opus 5.5, 2026-12-12]
                .environment(status)
                .environment(prefixes)
                .environment(plugins)
                .frame(minWidth: 720, minHeight: 460)
                .reinstallConfirmation(menuReinstall) // fork [Claude Opus 5.6, 2026-12-23]
                // Status never shows the prefix banner, so a result that lands there is kept
                .onChange(of: pane) { old, _ in if old != .status { prefixes.forgetOutcome() } }
                .onChange(of: status.snapshot?.installedRunners.map(\.id)) {
                    if prefixes.hasLoaded { Task { await prefixes.load() } }
                }
                .sheet(isPresented: $showsFundingNotice) {
                    FundingNoticeSheet { FundingNotice.markSeen() }
                }
        }
        .defaultSize(width: 900, height: 760)
        .commands { menus }
    }

    @CommandsBuilder
    private var menus: some Commands {
        CommandGroup(replacing: .newItem) {}

        CommandGroup(replacing: .appInfo) {
            Button("About Rosetta-ish") { AboutCredits.show() }
        }

        CommandGroup(after: .appInfo) {
            Button(updater.menuTitle) { updater.check() } // fork: opens the releases page while there is no update feed [Claude Opus 5.6, 2026-12-23]
        }

        CommandGroup(after: .help) {
            Divider()
            Button("Support Wine Development…") { showsFundingNotice = true }
            Button("Support CodeWeavers") { NSWorkspace.shared.open(ProjectLinks.crossOver) }
        }

        CommandGroup(after: .sidebar) {
            Button("Status") { pane = .status }
                .keyboardShortcut("1", modifiers: .command)
            Button("Prefixes") { pane = .prefixes }
                .keyboardShortcut("2", modifiers: .command)
            Button("Prefix Backups") { pane = .backups }
                .keyboardShortcut("3", modifiers: .command)
            Button("Plugins") { pane = .plugins }
                .keyboardShortcut("4", modifiers: .command)

            Divider()

            Button("Refresh") {
                Task {
                    switch pane {
                    case .status: await status.refresh()
                    case .prefixes, .backups: await prefixes.load()
                    case .plugins: await plugins.load()
                    }
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(pane == .status ? !status.isIdle : pane == .plugins ? plugins.isLoading : prefixes.isLoading)

            Divider()
        }

        CommandMenu("Setup") {
            Button("Install") { pane = .status; status.requestInstall(asking: menuReinstall) } // fork: asks when already installed [Claude Opus 5.6, 2026-12-23]
                .keyboardShortcut("i", modifiers: .command)
                .disabled(!status.canInstall)

            Button("Set Up Compatibility Tool") {
                pane = .status
                Task { await status.requestCompatibilityTool() }
            }
            .disabled(!status.canInstall || status.setupSource == nil)

            Button("Fetch Valve Binaries") { pane = .status; Task { await status.fetchValveBinaries() } }
                .disabled(!status.canInstall)

            Divider()

            updateBlockCommand

            Button("Repair Steam") { pane = .status; status.pendingConfirmation = .replaceSteam }
                .disabled(!status.isIdle)

            Divider()

            Button("Reveal Log in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([AppLog.file])
            }
        }

        prefixMenu
    }

    @CommandsBuilder
    private var prefixMenu: some Commands {
        CommandMenu("Prefix") {
            Button("Run Program…") {
                if let prefix = prefixTarget { prefixes.chooseExecutable(for: prefix) }
            }
            .disabled(prefixTarget == nil)

            Divider()

            ForEach(WineTool.allCases, id: \.self) { tool in
                Button(tool.label) {
                    if let prefix = prefixes.selectedPrefix { prefixes.open(tool, for: prefix) }
                }
                .disabled(prefixTarget == nil)
            }

            Divider()

            Button("Reveal in Finder") {
                if let prefix = prefixes.selectedPrefix { prefixes.reveal(prefix) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(prefixes.selectedPrefix == nil)

            Divider()

            Button(PrefixPrompt.backUpButton(selectionTargets)) {
                if !selectionTargets.isEmpty {
                    pane = .prefixes
                    prefixes.pendingConfirmation = .backUp(selectionTargets)
                }
            }
            .disabled(selectionTargets.isEmpty)

            if prefixes.tools.count > 1 {
                Menu(PrefixPrompt.rebuildButton(selectionTargets)) {
                    ForEach(prefixes.tools) { tool in
                        Button(tool.display) {
                            pane = .prefixes
                            prefixes.pendingConfirmation = .rebuild(selectionTargets, tool)
                        }
                    }
                }
                .disabled(selectionTargets.isEmpty)
            } else {
                Button(PrefixPrompt.rebuildButton(selectionTargets)) {
                    if let tool = prefixes.tools.first, !selectionTargets.isEmpty {
                        pane = .prefixes
                        prefixes.pendingConfirmation = .rebuild(selectionTargets, tool)
                    }
                }
                .disabled(selectionTargets.isEmpty || prefixes.tools.isEmpty)
            }

            Button(PrefixPrompt.deleteButton(selectionTargets)) {
                if !selectionTargets.isEmpty {
                    pane = .prefixes
                    prefixes.pendingConfirmation = .delete(selectionTargets)
                }
            }
            .disabled(selectionTargets.isEmpty)
        }
    }

    private var prefixTarget: WinePrefix? {
        prefixes.isBusy ? nil : prefixes.selectedPrefix
    }

    private var selectionTargets: [WinePrefix] {
        prefixes.isBusy ? [] : prefixes.selectedPrefixes
    }

    @ViewBuilder
    private var updateBlockCommand: some View {
        if status.snapshot?.updateBlocked == true {
            Button("Allow Client Updates") { pane = .status; Task { await status.setUpdateBlock(false) } }
                .disabled(!status.isIdle)
        } else {
            Button("Block Client Updates") { pane = .status; status.pendingConfirmation = .blockUpdates }
                .disabled(!status.isIdle || status.snapshot == nil)
        }
    }
}
