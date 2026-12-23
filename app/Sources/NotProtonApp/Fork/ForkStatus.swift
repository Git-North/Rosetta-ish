// The Status screen's MetalSharp Wine section and its download action, kept out of upstream's
// StatusView and SystemStatus. Why: those files change in most upstream releases; here they get
// one-line hooks only. [Claude Opus 5.5, 2026-12-11]

import SwiftUI

extension SystemStatus {
    // Downloads MetalSharp-Wine's release into a scratch folder, copies its Wine tree out as a runner and
    // removes the scratch folder (the runner's files are clones, so they outlive it). Why a temporary folder:
    // the unpacked app is 3.3 GB nobody needs afterwards. [Claude Sonnet 5.5, 2026-12-04]
    func downloadMetalSharp(replacingExisting: Bool = false) async {
        await perform(from: MetalSharpInstaller.step) { progress in
            guard let build = MetalSharpInstaller.build else {
                throw StepFailure(step: MetalSharpInstaller.step,
                                  detail: String(localized: "This build of Rosetta-ish supports no MetalSharp Wine release."))
            }
            let work = FileManager.default.temporaryDirectory.appending(path: "rosettaish-metalsharp")
            defer { try? FileManager.default.removeItem(at: work) }
            let app = try await MetalSharpInstaller.fetch(into: work) { progress($0.label) }
            let lock = try DeploymentContent.acquireInstallationLock()
            defer { lock.release() }
            try await requireInstallableContent()
            let result = try await Task.detached(priority: .userInitiated) {
                try RunnerSetup.run(fromMetalSharp: app, build: build, replacingExisting: replacingExisting) {
                    progress($0.label)
                }
            }.value
            return runnerOutcome(result)
        }
    }
}

// One section for the pinned MetalSharp release: download it, or reinstall or repair the copy. Same
// states as a Highball engine row. Hook: StatusView's list, after the Highball section.
// [Claude Sonnet 5.5, 2026-12-04; moved into its own view by Claude Opus 5.5, 2026-12-11]
struct MetalSharpSection: View {
    let snapshot: StatusSnapshot
    @Environment(SystemStatus.self) private var status
    @State private var reinstall = ReinstallGate() // [Claude Sonnet 5.5, 2026-12-23]

    var body: some View {
        Section {
            if let build = MetalSharpInstaller.build {
                let copy = SystemStatus.highballCopy(build.id, installed: snapshot.installedRunners, runner: snapshot.runner)
                let size = MetalSharpInstaller.release.bytes.formatted(.byteCount(style: .file))
                let value: String = switch copy {
                case .notSetUp: String(localized: "Not installed. Open-source arm64 Wine with FEX for x86 games, needing neither Rosetta nor CrossOver. Rosetta-ish downloads it from GitHub (\(size)).")
                case .ready: String(localized: "Ready. Pick \(build.tools.first?.display ?? "") under a game's Properties → Compatibility.")
                case .needsRepair: String(localized: "Parts of the copy are missing.")
                }
                StatusRow(
                    title: String(localized: "MetalSharp Wine \(build.releaseVersion)"),
                    value: value,
                    tone: copy == .ready ? .ok : (copy == .notSetUp ? .info : .warning),
                    detail: build.id,
                    trailing: copy == .notSetUp ? nil : buildSize(build.id),
                    action: StatusAction(
                        label: copy == .notSetUp ? String(localized: "Download") : String(localized: "Reinstall"),
                        isProminent: copy != .ready,
                        isEnabled: status.canInstall
                    ) {
                        // A Reinstall downloads again, so it asks first; the first Download does not. [Claude Sonnet 5.5, 2026-12-23]
                        if copy == .notSetUp {
                            Task { await status.downloadMetalSharp() }
                        } else {
                            reinstall.ask(ReinstallText.download(
                                name: String(localized: "MetalSharp Wine \(build.releaseVersion)"),
                                bytes: MetalSharpInstaller.release.bytes, needs: MetalSharpInstaller.diskNeeded)
                            ) { Task { await status.downloadMetalSharp(replacingExisting: true) } }
                        }
                    }
                )
                MacOSWarningRow(build: build) // [Claude Sonnet 5.5, 2026-12-13]
            }
        } header: {
            Text("MetalSharp Wine (free, no Rosetta)")
        }
        .reinstallConfirmation(reinstall)
    }

    private func buildSize(_ build: String) -> String? { forkBuildSize(build, status: status) }
}

// Same as StatusView's private buildSize, which the fork's views cannot reach. Shared by the MetalSharp and
// Whisky sections. [Claude Opus 5.5, 2026-12-11; shared by Claude Sonnet 5.5, 2026-12-12]
@MainActor
private func forkBuildSize(_ build: String, status: SystemStatus) -> String? {
    guard let runner = status.runnerSizes[build] else { return nil }
    let flavors = SupportedRunners.build(id: build)?.tools.map(\.flavor) ?? []
    return StatusView.sizeText(runner: runner, templates: status.templateSizes[build] ?? [:], flavors: flavors)
}

extension SystemStatus {
    // Downloads Whisky's Libraries.tar.gz into a scratch folder, copies its Wine tree out as a runner and
    // removes the scratch folder (the runner's files are clones, so they outlive it). Why a temporary folder:
    // the unpacked release is 1.3 GB nobody needs afterwards. Same steps as downloadMetalSharp.
    // [Claude Sonnet 5.5, 2026-12-12]
    func downloadWhisky(replacingExisting: Bool = false) async {
        await perform(from: WhiskyInstaller.step) { progress in
            guard let build = WhiskyInstaller.build else {
                throw StepFailure(step: WhiskyInstaller.step,
                                  detail: String(localized: "This build of Rosetta-ish supports no Whisky Wine release."))
            }
            let work = FileManager.default.temporaryDirectory.appending(path: "rosettaish-whisky")
            defer { try? FileManager.default.removeItem(at: work) }
            let libraries = try await WhiskyInstaller.fetch(into: work) { progress($0.label) }
            let lock = try DeploymentContent.acquireInstallationLock()
            defer { lock.release() }
            try await requireInstallableContent()
            let result = try await Task.detached(priority: .userInitiated) {
                try RunnerSetup.run(fromWhisky: libraries, build: build, replacingExisting: replacingExisting) {
                    progress($0.label)
                }
            }.value
            return runnerOutcome(result)
        }
    }
}

// One section for the pinned Whisky release: download it, or reinstall or repair the copy. Same states as the
// MetalSharp row. Hook: StatusView's list, after the MetalSharp section. Why the D3DMetal sentence: the
// release has none (Apple's licence), so DirectX 12 games need another runner. [Claude Sonnet 5.5, 2026-12-12]
struct WhiskySection: View {
    let snapshot: StatusSnapshot
    @Environment(SystemStatus.self) private var status
    @State private var reinstall = ReinstallGate() // [Claude Sonnet 5.5, 2026-12-23]

    var body: some View {
        Section {
            if let build = WhiskyInstaller.build {
                let copy = SystemStatus.highballCopy(build.id, installed: snapshot.installedRunners, runner: snapshot.runner)
                let size = WhiskyInstaller.release.bytes.formatted(.byteCount(style: .file))
                let value: String = switch copy {
                case .notSetUp: String(localized: "Not installed. Whisky's open-source Wine, CrossOver 26.3's changes on Wine 11.19 with Whisky's fixes, run by Rosetta 2. It has no D3DMetal. Rosetta-ish downloads it from GitHub (\(size)).")
                case .ready: String(localized: "Ready. Pick \(build.tools.first?.display ?? "") under a game's Properties → Compatibility.")
                case .needsRepair: String(localized: "Parts of the copy are missing.")
                }
                StatusRow(
                    title: String(localized: "Whisky Wine \(build.releaseVersion)"),
                    value: value,
                    tone: copy == .ready ? .ok : (copy == .notSetUp ? .info : .warning),
                    detail: build.id,
                    trailing: copy == .notSetUp ? nil : forkBuildSize(build.id, status: status),
                    action: StatusAction(
                        label: copy == .notSetUp ? String(localized: "Download") : String(localized: "Reinstall"),
                        isProminent: copy != .ready,
                        isEnabled: status.canInstall
                    ) {
                        // Same as the MetalSharp row. [Claude Sonnet 5.5, 2026-12-23]
                        if copy == .notSetUp {
                            Task { await status.downloadWhisky() }
                        } else {
                            reinstall.ask(ReinstallText.download(
                                name: String(localized: "Whisky Wine \(build.releaseVersion)"),
                                bytes: WhiskyInstaller.release.bytes, needs: WhiskyInstaller.diskNeeded)
                            ) { Task { await status.downloadWhisky(replacingExisting: true) } }
                        }
                    }
                )
                MacOSWarningRow(build: build) // [Claude Sonnet 5.5, 2026-12-13]
            }
        } header: {
            Text("Whisky Wine (free, needs Rosetta)")
        }
        .reinstallConfirmation(reinstall)
    }
}

extension SystemStatus {
    // Fetches one add-on's newest release (or its pinned backup) into the support folder, then rewrites the
    // plugin files so its switch shows in Steam. [Claude Opus 5.5, 2026-12-12]
    func download(_ addon: ForkAddon) async {
        await perform(from: addon.step) { progress in
            let got = try await addon.install { progress($0.label) }
            ForkPlugins.write()
            let done = String(localized: "\(addon.name) is installed from \(got.source) (\(got.version)).")
            return addon.isBackup(got) ? "\(done) \(ForkAddonsSection.backupNote)" : done // [Claude Opus 5.6, 2026-12-22]
        }
    }
}

// The fork's add-ons on the Status screen: download or update each one, and x87sidecar's switch that turns
// it on for every Highball game. Per-game switches for all of them are in each game's properties in Steam
// (Fork/ForkPlugins.swift), which this section also writes when it appears. Hook: StatusView's list, after
// the MetalSharp section. Why a revision counter: the state lives on disk, which SwiftUI doesn't watch.
// Why x87sidecar is off by default: it relies on Rosetta's internals and a few x87 state instructions run
// slower, so Highball itself turns it on per game. [Claude Opus 5.5, 2026-12-12]
struct ForkAddonsSection: View {
    @Environment(SystemStatus.self) private var status
    @State private var revision = 0
    // One add-on's folder name, or "d3dmetal", when the Parchment layout shows a single add-on; nil shows all.
    // [Claude Opus 5.5, 2026-12-12]
    var only: String?

    init(only: String? = nil) { self.only = only }

    static func about(_ addon: ForkAddon) -> String {
        switch addon.folder {
        case "x87sidecar": String(localized: "Speeds up x87 maths in older 32-bit games on the Highball runner under Rosetta 2.")
        case "moltenvk": String(localized: "The newest MoltenVK from Khronos, for games that use DXVK or Vulkan. Mostly helps CrossOver; Highball's own is already patched 1.4.2.")
        case "kosmickrisp": String(localized: "Experimental. Mesa's Vulkan driver for the Highball runner, used with upstream DXVK. Needs DXVK below.")
        // MetalStream had DXVK's text, the old default. [Claude Opus 5.6, 2026-12-22]
        case "metalstream": String(localized: "Lets games with NVIDIA Streamline use DLSS Frame Generation through D3DMetal. For the frame generation switch on Whisky.")
        case "dxvk": String(localized: "Upstream DXVK, used only with KosmicKrisp.")
        default: ""
        }
    }

    static let backupNote = String(localized: "This is an older backup copy, because the newest could not be downloaded. Try Update later.")

    var body: some View {
        let _ = revision
        Section {
            ForEach(ForkAddons.all.filter { only == nil || only == $0.folder }, id: \.folder) { addon in
                let installed = addon.installed
                StatusRow(
                    title: addon.name,
                    value: (installed.map { String(localized: "Installed from \($0.source) (\($0.version)). ") } ?? "")
                        + Self.about(addon)
                        + (installed.map(addon.isBackup) == true ? " " + Self.backupNote : ""),
                    tone: installed == nil ? .info : .ok,
                    action: StatusAction(
                        label: installed == nil ? String(localized: "Download") : String(localized: "Update"),
                        isProminent: false,
                        isEnabled: status.canInstall
                    ) {
                        Task {
                            await status.download(addon)
                            revision += 1
                        }
                    }
                )
                MacOSWarningRow(key: addon.folder) // macOS range, Fork/MacOSSupport.swift [Claude Sonnet 5.5, 2026-12-13]
            }
            if only == nil || only == "d3dmetal" { D3DMetalRows() } // Apple's D3DMetal, imported in a window (Fork/D3DMetalWindow.swift) [Claude Sonnet 5.5, 2026-12-12]
            if ForkAddons.x87sidecar.installed != nil, only == nil || only == ForkAddons.x87sidecar.folder {
                StatusRow(
                    title: String(localized: "Use x87sidecar with every Highball game"),
                    value: String(localized: "For one game, its switch in Steam or ROSETTA_X87=0 or 1 in its launch options wins."),
                    toggle: Binding(
                        get: { ForkAddons.x87sidecar.isEnabled },
                        set: { on in
                            do { try ForkAddons.x87sidecar.setEnabled(on) } catch {
                                AppLog.note("x87sidecar switch: \(error.localizedDescription)")
                            }
                            revision += 1
                        }
                    )
                )
            }
        } header: {
            Text("Add-ons (per-game switches are in each game's properties in Steam)")
        }
        .task { ForkPlugins.write() }
    }
}
