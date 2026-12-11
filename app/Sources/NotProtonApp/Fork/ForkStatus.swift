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
            let work = FileManager.default.temporaryDirectory.appending(path: "protonish-metalsharp")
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
                    ) { Task { await status.downloadMetalSharp(replacingExisting: copy != .notSetUp) } }
                )
            }
        } header: {
            Text("MetalSharp Wine (free, no Rosetta)")
        }
    }

    // Same as StatusView's private buildSize, which this view cannot reach. [Claude Opus 5.5, 2026-12-11]
    private func buildSize(_ build: String) -> String? {
        guard let runner = status.runnerSizes[build] else { return nil }
        let flavors = SupportedRunners.build(id: build)?.tools.map(\.flavor) ?? []
        return StatusView.sizeText(runner: runner, templates: status.templateSizes[build] ?? [:], flavors: flavors)
    }
}
