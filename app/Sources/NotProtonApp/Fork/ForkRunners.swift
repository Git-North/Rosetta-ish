// The fork's two extra runners, kept out of upstream's files. Why: upstream merges then touch only
// one-line hooks, listed in docs/FORK-RUNNERS.md ("Keeping upstream merges easy"); everything else
// here is new code upstream never edits. [Claude Opus 5.5, 2026-12-11]

import Foundation

// The runner builds this fork adds after upstream's own list. Hook: SupportedRunners.all.
// [Claude Opus 5.5, 2026-12-11]
enum ForkRunners {
    static let builds: [RunnerBuild] = [
        // MetalSharp-Wine 11.12's arm64 app (Wine 11.22, FEX for x86 code; github.com/metalsharp/MetalSharp-Wine).
        // Nothing is patched: its ntdll has WineForge's Steam bridge built in, so no ntdll is pinned either;
        // the loader hash identifies the release. [Claude Sonnet 5.5, 2026-12-04]
        RunnerBuild(
            bundleVersion: "11.12",
            releaseVersion: "11.12",
            flavor: "fex",
            loaderSHA256: "0935161631098f368760147cd3ef2a183c53959ba4e8f891e1750f9f0cc95b99",
            cleanNtdll: [:],
            patchedNtdll: [:],
            tools: [
                CompatTool(name: "protonish-metalsharp-11.12", flavor: .fex, display: "MetalSharp Wine 11.12 - FEX"),
            ],
            runtime: .metalsharp
        ),
    ]
}

// Upstream's list renamed to upstreamBuilds, so the fork's builds are added here and not inside
// upstream's array, where every new Highball release upstream adds would conflict with them.
// [Claude Opus 5.5, 2026-12-11]
extension SupportedRunners {
    static let all: [RunnerBuild] = upstreamBuilds + ForkRunners.builds
}

extension RunnerBuild {
    // The build's tools, plus an AArchX tool for each Highball build after its own. Why one rule here: every
    // Highball build runs under ocerz the same way, and a line per entry would repeat it. [Claude Sonnet 5.5, 2026-12-04]
    var servedTools: [CompatTool] {
        guard runtime == .highball, let first = tools.first else { return tools }
        let name = first.name.replacingOccurrences(of: "protonish-highball-", with: "protonish-highball-aarchx-")
        return tools + [CompatTool(name: name, flavor: .aarchx, display: "\(first.display) - AArchX")]
    }
}

extension CompatTool.Flavor {
    // Flavors with a prefix template of their own. aarchx runs the same x86_64 Wine as rosetta and
    // shares its x86_64-unix template, so counting it would list that folder twice. [Claude Sonnet 5.5, 2026-12-04]
    static let templateFlavors: [CompatTool.Flavor] = allCases.filter { $0 != .aarchx }
}

extension RuntimeKind {
    // MetalSharp's ntdll and lsteamclient carry their own Steam bridge, so its builds patch no ntdll
    // and get none of our builtins. [Claude Sonnet 5.5, 2026-12-04]
    var bringsSteamBridge: Bool { self == .metalsharp }
}

// MetalSharp-Wine's app tree copied flat into root: games run the inner loader bundle
// (aarch64-unix/wine.app), the only executable whose bundle carries the provisioning profile for its
// cross-architecture entitlement; bin/wine is the outer app's executable and is killed outside it.
// Its ntdll has WineForge's Steam bridge built in, switched on by WINEFORGE_STEAM_BRIDGE, so nothing
// is patched. No licence. [Claude Sonnet 5.5, 2026-12-04]
struct MetalSharpRuntime: WineRuntime {
    var kind: RuntimeKind { .metalsharp }

    func unixLoader(inRoot root: URL) -> URL {
        root.appending(path: "lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine")
    }

    func layout(root: URL, flavor: CompatTool.Flavor) -> PrefixTools.WineLayout {
        PrefixTools.WineLayout(
            loader: unixLoader(inRoot: root),
            server: root.appending(path: "bin/wineserver"),
            unixDir: root.appending(path: "lib/wine/aarch64-unix")
        )
    }

    func baseEnvironment(root: URL) -> [String: String] {
        ["WINEFORGE_STEAM_BRIDGE": "1"]
    }

    func accessStatus(root: URL) -> CrossOverLicense.Status {
        CrossOverLicense.Status(licensed: true, detail: "", diagnostic: "metalsharp: no licence")
    }
}

extension RunnerInstaller {
    // Copies MetalSharp-Wine.app's Contents (bin, lib, share beside the app's own files) as the runner
    // root, leaving the app itself untouched: its inner loader bundle keeps its signature and provisioning
    // profile. Same staging and move as the Highball clone. [Claude Sonnet 5.5, 2026-12-04]
    static func clone(fromMetalSharp app: URL, build: RunnerBuild, replacingExisting: Bool = false,
                      runners: URL = SupportPaths.runners) throws -> RunnerBuild {
        let fm = FileManager.default
        let target = runners.appending(path: "\(build.runtime.rawValue)-\(build.id)")
        if !hasClone(forBuild: build.id, runners: runners) || replacingExisting {
            let staging = runners.appending(path: ".\(target.lastPathComponent).new")
            try? fm.removeItem(at: staging)
            try copyPayload(from: app.appending(path: "Contents"), to: staging)
            if fm.fileExists(atPath: target.path(percentEncoded: false)) { try fm.removeItem(at: target) }
            try fm.moveItem(at: staging, to: target)
        }
        try verifyClone(build: build, root: target.appending(path: SupportPaths.clonedFolder))
        return build
    }
}

extension RunnerSetup {
    // MetalSharp: copied out of a downloaded app, then prepared like any runner. [Claude Sonnet 5.5, 2026-12-04]
    static func run(
        fromMetalSharp app: URL,
        build: RunnerBuild,
        replacingExisting: Bool = false,
        report: @Sendable (Phase) -> Void = { _ in }
    ) throws -> Outcome {
        report(.cloning)
        let build = try RunnerInstaller.clone(fromMetalSharp: app, build: build, replacingExisting: replacingExisting)
        return try prepare(build, report: report)
    }
}
