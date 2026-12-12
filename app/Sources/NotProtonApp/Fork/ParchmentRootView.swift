// The main window in the Parchment look: a glass title bar, a glass tab strip, a list panel and a details
// panel, and a glass status bar. Replaces upstream's sidebar (RootView, kept unchanged) through one line in
// App.swift. Why tabs and two panels: the one long Status page had grown too long to find things in.
// The menu's pane switches (⌘1–⌘4, Setup actions) still work through the same `pane` binding.
// [Claude Opus 5.5, 2026-12-12]

import SwiftUI

enum ParchmentTab: String, CaseIterable, Identifiable {
    case steam, engines, addons, prefixes, plugins

    var id: String { rawValue }

    var label: String {
        switch self {
        case .steam: String(localized: "Steam")
        case .engines: String(localized: "Engines")
        case .addons: String(localized: "Add-ons")
        case .prefixes: String(localized: "Prefixes")
        case .plugins: String(localized: "Plugins")
        }
    }
}

// Where the window is: the tab, the item picked in each tab, and whether Apple's D3DMetal page fills the
// window. Shared so D3DMetalWindow.show can bring the page up from anywhere. [Claude Opus 5.5, 2026-12-12]
@MainActor
@Observable
final class ParchmentNav {
    static let shared = ParchmentNav()

    var tab: ParchmentTab = .steam
    var picked: [ParchmentTab: String] = [:]
    var appleDownload = false

    func openAppleDownload() {
        tab = .addons
        picked[.addons] = "d3dmetal"
        appleDownload = true
    }
}

struct ParchmentItem: Identifiable {
    let id: String
    let name: String
    let ready: Bool
}

struct ParchmentRootView: View {
    @Binding var pane: Pane
    @Environment(SystemStatus.self) private var status
    @Environment(PrefixesModel.self) private var prefixes
    @State private var nav = ParchmentNav.shared
    @State private var addonRevision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            titleBar
            tabStrip
            if nav.tab == .addons && nav.appleDownload {
                ParchmentPanel(title: String(localized: "Get D3DMetal from Apple")) {
                    D3DMetalWindowView(model: D3DMetalDownload.shared) { D3DMetalDownload.shared.leave(); nav.appleDownload = false }
                        .buttonStyle(ParchmentButtonStyle())
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    ParchmentPanel(title: nav.tab.label) { list }
                        .frame(width: 230)
                    ParchmentPanel(title: String(localized: "Details")) {
                        VStack(spacing: 0) {
                            details.frame(maxHeight: .infinity)
                            // The third-party terms for what this panel is about (Fork/ParchmentTerms.swift) [Claude Opus 5.5, 2026-12-12]
                            ParchmentTermsBar(terms: ParchmentTerms.links(tab: nav.tab, item: pickedID))
                        }
                    }
                }
            }
            statusBar
        }
        .padding(18)
        .foregroundStyle(Parchment.ink)
        .tint(Parchment.ink)
        .environment(\.parchment, true)
        .scrollContentBackground(.hidden)
        .background(ParchmentBackdrop())
        .preferredColorScheme(.light)
        // The window's title bar (also its toolbar) in the same flat ink as the panel title bars. The user's
        // words: "can you make this bar the dark brown we used". Why our own title: the window keeps the light
        // look, which wins over the toolbar's dark scheme, so the system title stayed black on ink; and the
        // embedded upstream views' navigationTitle said "Status" on the Steam, Engines and Add-ons tabs. It
        // reads "Rosetta-ish — <tab>" now, in light paper. [Claude Opus 5.5, 2026-12-13]
        .toolbarBackground(Parchment.ink, for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .toolbarColorScheme(.dark, for: .windowToolbar)
        .toolbar(removing: .title)
        .toolbar { ParchmentWindowTitle(text: ParchmentWindowTitle.text(for: nav.tab)) }
        .frame(minWidth: 860, minHeight: 620)
        .onChange(of: pane, initial: true) { _, wanted in follow(pane: wanted) }
        .onChange(of: nav.tab) { syncPane() }
        .onChange(of: nav.picked) { syncPane() }
        .onChange(of: status.highlightedRow) { _, row in
            // A CrossOver row is being pointed at (an added copy that is already listed)
            if row != nil { nav.tab = .engines; nav.picked[.engines] = "crossover" }
        }
        .onReceive(NotificationCenter.default.publisher(for: .d3dMetalImported)) { _ in addonRevision += 1 }
        // Asks after an install whether to share identical files (Fork/CloneDedupStatus.swift) [Claude Opus 5.5, 2026-12-12]
        .modifier(CloneDedup.Ask())
    }

    // MARK: Bars

    private var titleBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("Rosetta-ish").font(.system(size: 22, weight: .medium)).tracking(1.6)
            Text("Windows games in Steam on your Mac").font(.system(size: 14)).tracking(0.6)
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .parchmentGlass()
    }

    private var tabStrip: some View {
        HStack(spacing: 0) {
            ForEach(ParchmentTab.allCases) { tab in
                let on = tab == nav.tab
                Text(tab.label)
                    .font(.system(size: 14, weight: .medium)).tracking(0.6)
                    .foregroundStyle(on ? Parchment.lightPaper : Parchment.ink)
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(on ? Parchment.ink : .clear)
                    .contentShape(Rectangle())
                    .onTapGesture { nav.tab = tab }
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(3)
        .parchmentGlass()
    }

    private var statusBar: some View {
        HStack {
            Text("Rosetta-ish \(Self.version)")
            Spacer()
            if let activity = status.activity {
                Text(activity).lineLimit(1)
                Spacer()
            }
            Text(steamState)
        }
        .font(.system(size: 13)).tracking(0.4)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .parchmentGlass()
    }

    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var steamState: String {
        guard let snapshot = status.snapshot else { return String(localized: "Checking…") }
        let state: String = switch snapshot.steam {
        case .steamMissing: String(localized: "Steam: not found")
        case .notInstalled: String(localized: "Steam: Rosetta-ish not installed")
        case .installed: String(localized: "Steam: installed")
        case .outdated: String(localized: "Steam: update available")
        case .foreign: String(localized: "Steam: another dylib is present")
        }
        return snapshot.steamRunning ? state + String(localized: ", Steam is running") : state
    }

    // MARK: List

    private var items: [ParchmentItem] {
        let _ = addonRevision
        let snapshot = status.snapshot
        switch nav.tab {
        case .steam:
            let installed: Bool = if case .installed = snapshot?.steam { true } else { false }
            return [
                ParchmentItem(id: "steam", name: String(localized: "Rosetta-ish in Steam"), ready: installed),
                ParchmentItem(id: "troubleshooting", name: String(localized: "Troubleshooting"),
                              ready: snapshot?.payload.isComplete ?? false),
                ParchmentItem(id: "about", name: String(localized: "About"), ready: true),
            ]
        case .engines:
            let installed = snapshot?.installedRunners ?? []
            func ready(_ build: RunnerBuild?) -> Bool {
                guard let build, let snapshot else { return false }
                return SystemStatus.highballCopy(build.id, installed: installed, runner: snapshot.runner) == .ready
            }
            return [
                ParchmentItem(id: "crossover", name: "CrossOver", ready: status.crossOverRows.contains { $0.copy == .ready }),
                ParchmentItem(id: "highball", name: "Highball", ready: installed.contains { $0.runtime == .highball }),
                ParchmentItem(id: "metalsharp", name: "MetalSharp Wine", ready: ready(MetalSharpInstaller.build)),
                ParchmentItem(id: "whisky", name: "Whisky Wine", ready: ready(WhiskyInstaller.build)),
            ]
        case .addons:
            return ForkAddons.all.map { ParchmentItem(id: $0.folder, name: $0.name, ready: $0.installed != nil) }
                + [ParchmentItem(id: "d3dmetal", name: "D3DMetal", ready: D3DMetalStore.isComplete())]
        case .prefixes:
            return [
                ParchmentItem(id: "prefixes", name: String(localized: "Game prefixes"), ready: !prefixes.prefixes.isEmpty),
                ParchmentItem(id: "backups", name: String(localized: "Backups"), ready: !prefixes.backups.isEmpty),
            ]
        case .plugins:
            return [ParchmentItem(id: "plugins", name: String(localized: "Steam plugins"), ready: true)]
        }
    }

    private var pickedID: String {
        let list = items
        if let id = nav.picked[nav.tab], list.contains(where: { $0.id == id }) { return id }
        return list.first?.id ?? ""
    }

    private var list: some View {
        let current = pickedID
        return ScrollView {
            VStack(spacing: 5) {
                ForEach(items) { item in
                    let on = item.id == current
                    HStack(spacing: 10) {
                        ParchmentSquare(filled: item.ready, color: on ? Parchment.lightPaper : Parchment.ink)
                        Text(item.name).font(.system(size: 14)).tracking(0.4)
                            .foregroundStyle(on ? Parchment.lightPaper : Parchment.ink)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .modifier(ParchmentRowFill(on: on))
                    .overlay(alignment: .leading) {
                        if on { Rectangle().fill(Parchment.ink).frame(width: 7, height: 7).offset(x: -13) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { nav.picked[nav.tab] = item.id }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.leading, 20).padding([.top, .trailing, .bottom], 8)
        }
    }

    // MARK: Details

    @ViewBuilder
    private var details: some View {
        switch (nav.tab, pickedID) {
        case (.steam, "troubleshooting"): StatusView(part: .troubleshooting)
        case (.steam, "about"): StatusView(part: .about)
        case (.steam, _): StatusView(part: .steam)
        case (.engines, "highball"): StatusView(part: .highball)
        case (.engines, "metalsharp"): StatusView(part: .metalSharp)
        case (.engines, "whisky"): StatusView(part: .whisky)
        case (.engines, _): StatusView(part: .crossOver)
        case (.addons, let id): StatusView(part: .addon(id)).id(id)
        case (.prefixes, "backups"): BackupsView().modifier(EmbeddedTable())
        case (.prefixes, _): PrefixesView().modifier(EmbeddedTable())
        case (.plugins, _): PluginsView().modifier(EmbeddedTable())
        }
    }

    // MARK: The menu's panes

    // A pane picked from the menu or a Setup action: open the matching tab. Status actions keep whichever
    // Status tab is open, so a dialog they raise shows where the user already is.
    private func follow(pane wanted: Pane) {
        switch wanted {
        case .status: if [.prefixes, .plugins].contains(nav.tab) { nav.tab = .steam }
        case .prefixes: nav.tab = .prefixes; nav.picked[.prefixes] = "prefixes"
        case .backups: nav.tab = .prefixes; nav.picked[.prefixes] = "backups"
        case .plugins: nav.tab = .plugins
        }
    }

    // The other way: keep `pane` in step so the menu's Refresh and the prefix menu act on what is shown
    private func syncPane() {
        let shown: Pane = switch nav.tab {
        case .steam, .engines, .addons: .status
        case .prefixes: pickedID == "backups" ? .backups : .prefixes
        case .plugins: .plugins
        }
        if pane != shown { pane = shown }
    }
}

// Solid ink for the picked row, flat paper for the rest. Why a modifier: the two backgrounds are different view
// types, which a ternary can't hold. [Claude Opus 5.5, 2026-12-12]
private struct ParchmentRowFill: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.parchmentInk() } else { content.parchmentPaper() }
    }
}

// Upstream's Prefixes, Backups and Plugins tables inside a glass panel: no table background or alternating
// rows, so the glass shows through. [Claude Opus 5.5, 2026-12-12]
private struct EmbeddedTable: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds(.disabled)
            .foregroundStyle(Parchment.ink)
            .padding(6)
    }
}

// The title on the ink title bar, in light paper, flat: no glass capsule behind it on macOS 26.
// [Claude Opus 5.5, 2026-12-13]
struct ParchmentWindowTitle: ToolbarContent {
    let text: String

    // "Rosetta-ish — Steam": the app's name from its bundle, then the open tab. The user's words:
    // "Rosetta-ish — Status, and do this while at it". [Claude Opus 5.5, 2026-12-13]
    static func text(for tab: ParchmentTab, bundle: Bundle = .main) -> String {
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Rosetta-ish"
        return "\(name) — \(tab.label)"
    }

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .navigation) { label }.sharedBackgroundVisibility(.hidden)
            // Keeps the Status page's Refresh button at the right edge, where it sat beside the system title
            ToolbarSpacer(.flexible)
        } else {
            ToolbarItem(placement: .navigation) { label }
        }
    }

    private var label: some View {
        Text(text).font(.headline).foregroundStyle(Parchment.lightPaper)
    }
}
