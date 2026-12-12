// The fork's two extra runners, kept out of upstream's files. Why: upstream merges then touch only
// one-line hooks, listed in docs/FORK-RUNNERS.md ("Keeping upstream merges easy"); everything else
// here is new code upstream never edits. [Claude Opus 5.5, 2026-12-11]

import Foundation

// The runner builds this fork adds after upstream's own list. Hook: SupportedRunners.all.
// [Claude Opus 5.5, 2026-12-11]
enum ForkRunners {
    static let builds: [RunnerBuild] = [
        // Whisky v4.8.11's WineCX, see Fork/WhiskyRunner.swift. [Claude Sonnet 5.5, 2026-12-12]
        WhiskyRunner.build,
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
        // CrossOver Preview 27.0.0.41428 (20261211), ARM64 app, which upstream doesn't pin yet. Hashes and hook
        // sites read from the installed app with ntdll-patch/resolve.py; payloads built with build.sh,
        // build32.sh and build64.sh, then applied with apply.py to get the patched hashes. If upstream pins
        // this build, take theirs and drop this entry. [Claude Opus 5.5, 2026-12-12]
        RunnerBuild(
            bundleVersion: "27.0.0.41428",
            releaseVersion: "20261211",
            flavor: "fex",
            loaderSHA256: "520b00c01ff4a4f2f6dcda38da0336b1f29e004c4333c82dc90fffd67a799f97",
            cleanNtdll: [
                .x86_64Windows: "a910e61998ae456005117d8201967fb56c4a4623ffaf1953802aab8cdf792d6f",
                .i386Windows: "a410b950a4c717beb2b27165b616fef044770497677b885c7a76cd9d08b29707",
                .aarch64Windows: "391bf63aeda97627849edc9df06e53cd569180370d45985f66ceb57668e5f44d",
            ],
            patchedNtdll: [
                .x86_64Windows: "fb2b3634a945717d02e2eaad5836ba956f9217c27378879dfe0e1469ddb80297",
                .i386Windows: "6c9b3e4f15238ba7d27e9829b39762f1f9e444058728dadcf4365b14dbd0b525",
                .aarch64Windows: "252a0140c48da92d6773159a545736618988a66600868103e5f862da814cd701",
            ],
            tools: [
                CompatTool(name: "protonish-fex-41428", flavor: .fex, display: "CrossOver 2026 12 11-ARM64 - FEX"),
                CompatTool(name: "protonish-fex-rosetta-41428", flavor: .rosetta, display: "CrossOver 2026 12 11-ARM64 - Rosetta"),
            ]
        ),
    ]

    // Steam-bridge patches for the fork's CrossOver builds, looked up after upstream's table.
    // Hook: NtdllPatcher.patches(for:). Values from resolve.py on 41428's own ntdll.dll files.
    // [Claude Opus 5.5, 2026-12-12]
    static let ntdllPatches: [String: [NtdllPatch]] = [
        WhiskyRunner.build.id: WhiskyRunner.ntdllPatches, // [Claude Sonnet 5.5, 2026-12-12]
        "27.0.0.41428-fex": [
            NtdllPatch(
                arch: .x86_64Windows,
                payloadResource: "detour2-fex-41428",
                payloadSHA256: "9fec26cf108cdce89db3b34c09bf70c9c2b30f8b75bb8d00f84e37df3a524a1f",
                caveRVA: 0xb5000,
                payloadRVA: 0xb5000,
                hooks: [
                    NtdllHook(rva: 0x34b89, stolen: [0x48, 0x8b, 0x84, 0x24, 0x10, 0x01, 0x00, 0x00]),
                ],
                caveSize: 0x1000,
                cavePad: 0x00,
                machine: 0x8664,
                magic: 0x20b,
                imageBase: 0x1_8000_0000,
                placement: .section
            ),
            NtdllPatch(
                arch: .i386Windows,
                payloadResource: "detour32-fex-41428",
                payloadSHA256: "038a58abfae37887be20e807d6d19bbd26b8b6bea3b4510b84dc87af57b9b750",
                caveRVA: 0x6b4e5,
                payloadRVA: 0x6b4f0,
                hooks: [
                    NtdllHook(rva: 0x2f07d, stolen: [0x8b, 0x45, 0x14, 0xa8, 0x02]),
                ],
                caveSize: 2843,
                cavePad: 0xcc,
                machine: 0x14c,
                magic: 0x10b,
                imageBase: 0x1000_0000
            ),
            NtdllPatch(
                arch: .aarch64Windows,
                payloadResource: "detour64-fex-41428",
                payloadSHA256: "2d094b34d6fe170def53831d6f815c94e34ac114fadd0b3a516b43ac3f7b237c",
                caveRVA: 0x101db5,
                payloadRVA: 0x101dc0,
                hooks: [
                    NtdllHook(rva: 0x487a8, stolen: [0x1f, 0x20, 0x03, 0xd5]),
                    NtdllHook(rva: 0xa80c8, stolen: [0x1f, 0x20, 0x03, 0xd5]),
                ],
                caveSize: 57931,
                cavePad: 0xcc,
                machine: 0xaa64,
                magic: 0x20b,
                imageBase: 0x1_8000_0000
            ),
        ],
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
        if runtime == .crossover, let fex = tools.first(where: { $0.flavor == .fex }) { return tools + [fex.crossArchTool] }
        guard runtime == .highball, let first = tools.first else { return tools }
        let name = first.name.replacingOccurrences(of: "protonish-highball-", with: "protonish-highball-aarchx-")
        return tools + [CompatTool(name: name, flavor: .aarchx, display: "\(first.display) - AArchX")]
    }
}

extension CompatTool {
    // The CrossArchitecture twin of a CrossOver FEX tool: same build and arm64 Wine, named and labelled
    // after it ("protonish-fex-41428" -> "protonish-crossarch-41428", "... - FEX" -> "... - CrossArchitecture").
    // Why derived: every ARM64 CrossOver build gets one, and SupportedRunners.tools(for:) then shows it only
    // where the clone holds Apple's translator (CrossArch.builds). [Claude Opus 5.5, 2026-12-12]
    var crossArchTool: CompatTool {
        let name = name.replacingOccurrences(of: "protonish-fex", with: "protonish-crossarch")
        let base = display.hasSuffix(" - FEX") ? String(display.dropLast(" - FEX".count)) : display
        return CompatTool(name: name, flavor: .crossarch, display: "\(base) - CrossArchitecture")
    }
}

// Which cloned CrossOver builds carry Apple's CrossArchitecture x86-to-arm64 translator. CrossOver Preview
// 27.0.0.41428 ships it in lib/apple_crossarchitecture; its cxcompatdb.so turns it on when CX_X86_EMULATOR
// is "crossarch" (the run script sets that). Why a file check and not a build list: the folder comes and
// goes with CrossOver releases, and it is the user's own copy, cloned like the rest of CrossOver and never
// put in our payload. [Claude Opus 5.5, 2026-12-12]
enum CrossArch {
    static let marker = "lib/apple_crossarchitecture/wine/aarch64-windows/libcrossarchitecture.dll"

    static func present(inRoot root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: marker).path(percentEncoded: false))
    }

    static func builds(in runners: URL = SupportPaths.runners) -> Set<String> {
        Set(RunnerStore.clonedBuilds(in: runners).filter {
            present(inRoot: SupportPaths.clonedRoot(forBuild: $0, runners: runners))
        })
    }
}

extension CompatTool.Flavor {
    // Flavors with a prefix template of their own. aarchx runs the same x86_64 Wine as rosetta and
    // shares its x86_64-unix template, so counting it would list that folder twice. [Claude Sonnet 5.5, 2026-12-04]
    // crossarch likewise shares fex's aarch64-unix one. [Claude Opus 5.5, 2026-12-12]
    static let templateFlavors: [CompatTool.Flavor] = allCases.filter { $0 != .aarchx && $0 != .crossarch }

    // Flavors that run CrossOver's arm64 Wine (aarch64-unix loader, arm64 prefix). Why one property: FEX
    // and CrossArchitecture differ only in which DLL translates x86 code inside that Wine. [Claude Opus 5.5, 2026-12-12]
    var runsArm64Wine: Bool { self == .fex || self == .crossarch }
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
