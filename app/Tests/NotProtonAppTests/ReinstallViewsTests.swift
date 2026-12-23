// Builds the Status screen's rows from stand-in data, with no window, so each Reinstall row's code runs and the
// button is really there. If these fail, a Reinstall row is missing from its section or the section no longer
// builds. Nothing is shown on screen and nothing is clicked: what only runs on a real click (the button's own
// Task) is not covered. [Claude Sonnet 5.5, 2026-12-23]

import AppKit
import Foundation
import SwiftUI
import Testing

@testable import NotProtonApp

@MainActor
@Suite("Reinstall rows on the Status screen")
struct ReinstallViewsTests {

    private func payload() -> PayloadState {
        PayloadState(expected: 0, present: 0, missing: [], overlayShimPresent: true, pluginHostPresent: true,
                     iconmakerPresent: true, appinfoPresent: true, highballEnvPresent: true, highballDBPresent: true,
                     ownlaunchPresent: true, signatureDatabase: "db", legacyCompatPresent: 0, legacyCompatExpected: 0,
                     manifestProblem: nil)
    }

    private func status(installed: [RunnerBuild], steam: SteamDeployment, engines: [HighballEngine] = [],
                        crossOver: [CrossOverInstall] = []) -> SystemStatus {
        let status = SystemStatus()
        var snapshot = StatusSnapshot(
            steam: steam, steamRunning: false, updateBlocked: false, crossOver: crossOver, crossOverLicense: [:],
            runner: .ready(builds: installed.map(\.id)), payload: payload())
        snapshot.installedRunners = installed
        snapshot.highball = engines
        snapshot.installContent = .current
        status.snapshot = snapshot
        return status
    }

    private func render(_ part: StatusPart, _ status: SystemStatus) -> NSHostingView<AnyView> {
        let view = NSHostingView(rootView: AnyView(
            StatusView(part: part).environment(status).environment(PrefixesModel())
                .frame(width: 800, height: 3000)))
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 3000)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width > 0)
        return view
    }

    // Why only "builds": a windowless SwiftUI view gives no accessibility tree to read the buttons from, so what the
    // rows say is guarded by the action tests in ReinstallConfirmTests; these make sure every section still builds
    // in each state and its new lines run.
    @Test("The Steam section builds with Rosetta-ish installed, and without")
    func steamRow() {
        _ = render(.steam, status(installed: [], steam: .installed(version: "1.0")))
        _ = render(.steam, status(installed: [], steam: .notInstalled))
    }

    // Breaks if Cmd-I reinstalls without the question again. Only states that ask or refuse are pressed: in the others
    // it would really install. [Claude Opus 5.6, 2026-12-23]
    @Test("The menu's Install asks when Rosetta-ish is already installed, and only then")
    func menuInstall() {
        let gate = ReinstallGate()
        let installed = status(installed: [], steam: .installed(version: "1.0"))
        #expect(installed.installRepeats)
        installed.requestInstall(asking: gate)
        #expect(gate.pending?.prompt == ReinstallText.rosettaish())

        let newer = ReinstallGate()
        installed.snapshot?.installContent = .newerInstalled
        installed.requestInstall(asking: newer)
        #expect(newer.pending == nil)

        #expect(!status(installed: [], steam: .notInstalled).installRepeats)
        #expect(!status(installed: [], steam: .outdated(deployed: "1.0", bundled: "2.0")).installRepeats)
        #expect(!SystemStatus().installRepeats)
    }

    @Test("The MetalSharp and Whisky sections build before and after their copy is set up")
    func downloadSections() throws {
        let metal = try #require(MetalSharpInstaller.build), whisky = try #require(WhiskyInstaller.build)
        for (part, build) in [(StatusPart.metalSharp, metal), (.whisky, whisky)] {
            _ = render(part, status(installed: [], steam: .notInstalled))
            _ = render(part, status(installed: [build], steam: .notInstalled))
        }
    }

    @Test("The Highball section builds before and after an engine is set up")
    func highballRow() throws {
        let build = try #require(HighballInstaller.build)
        let engine = HighballEngine(id: build.bundleVersion, directory: URL(filePath: "/tmp/engines/\(build.bundleVersion)"),
                                    displayName: "Engine", support: .supported(build))
        _ = render(.highball, status(installed: [build], steam: .notInstalled, engines: [engine]))
        _ = render(.highball, status(installed: [], steam: .notInstalled, engines: [engine]))
    }

    @Test("A set-up CrossOver build builds its row with the Reinstall menu item")
    func crossOverMenu() throws {
        let build = try #require(SupportedRunners.all.first)
        let install = CrossOverInstall(bundle: URL(filePath: "/Applications/CrossOver.app"),
                                       releaseVersion: build.releaseVersion, support: .supported(build))
        _ = render(.crossOver, status(installed: [build], steam: .notInstalled, crossOver: [install]))
    }
}
