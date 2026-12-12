// Whisky's Wine ("WineCX": CrossOver 26.3's changes on Wine 11.19, plus Whisky's own fixes) as a third
// engine next to CrossOver and Highball. Kept out of upstream's files like ForkRunners.swift; the hooks
// are listed in docs/FORK-RUNNERS.md. The build is frankea/Whisky's release v4.8.11 (Libraries.tar.gz),
// downloaded at the user's request and never bundled. [Claude Sonnet 5.5, 2026-12-12]

import Foundation

enum WhiskyRunner {

    // Whisky v4.8.11's Wine: x86_64 only, run under Rosetta, no wow64 split (no i386-unix folder). Its loader
    // ships unsigned, so Rosetta-ish re-signs it like Highball's. Hashes and hook sites come from the
    // release's own files: resolve.py on both ntdll.dll files, payloads from build.sh and build32.sh,
    // patched hashes from apply.py. [Claude Sonnet 5.5, 2026-12-12]
    static let build = RunnerBuild(
        bundleVersion: "4.8.11",
        releaseVersion: "4.8.11",
        flavor: nil,
        loaderSHA256: "990eb2a24809db681f24b1930cceb628da7cdae360580d24187110a74efe303a",
        cleanNtdll: [
            .x86_64Windows: "28beb285569b3c1b0e446f03304c90fa9a029849d4c11fe6ff5539d35634f09c",
            .i386Windows: "e6778dc8858b8e714654f7a6b718b5e6a39068ebe5214881ef23270be83ca17d",
        ],
        patchedNtdll: [
            .x86_64Windows: "384510c3b8bcacdc1e2209e1169817af92f7ebcc390f9f2e6431431ac0c2a0bc",
            .i386Windows: "dec62ff453ad4e7867126ef9d5e537557efdd164785f9ee2cf10a87773a843c3",
        ],
        tools: [
            CompatTool(name: "protonish-whisky-4.8.11", flavor: .rosetta, display: "Whisky Wine 4.8.11 (WineCX)"),
        ],
        runtime: .whisky
    )

    // Steam-bridge patches for the build above. Both caves sit in zero padding, so no section is added
    // (placement .padding, like Highball r19's x86_64 ntdll). [Claude Sonnet 5.5, 2026-12-12]
    static let ntdllPatches: [NtdllPatch] = [
        NtdllPatch(
            arch: .x86_64Windows,
            payloadResource: "detour2-whisky-4811",
            payloadSHA256: "6a897274f0eba3768cc91fb36a89b65ffa58058ff59c0f0150dff9c1dc409bf6",
            caveRVA: 0x9d920,
            payloadRVA: 0x9d920,
            hooks: [
                NtdllHook(rva: 0x64f06, stolen: [0x48, 0x83, 0xbc, 0x24, 0xf0, 0x00, 0x00, 0x00, 0x00]),
            ],
            caveSize: 1760,
            cavePad: 0x00,
            machine: 0x8664,
            magic: 0x20b,
            imageBase: 0x1_7000_0000
        ),
        NtdllPatch(
            arch: .i386Windows,
            payloadResource: "detour32-whisky-4811",
            payloadSHA256: "e22e92dec742b6b6b52d0bc10aea18c8fd1a73ecb508f83e57c1b80ec857de4c",
            caveRVA: 0x9b410,
            payloadRVA: 0x9b410,
            hooks: [
                NtdllHook(rva: 0x62810, stolen: [0xf6, 0x45, 0xb4, 0x02, 0x75, 0x29]),
            ],
            caveSize: 3056,
            cavePad: 0x00,
            machine: 0x14c,
            magic: 0x10b,
            imageBase: 0x7bc0_0000
        ),
    ]

    // What the release carries besides the Wine tree, copied into the runner untouched: the version plist.
    // DXVK and DXMT are not copied as they come: layoutRenderers below writes Wine's builtin marker into
    // them. D3DMetal is not in the release (Apple's licence); see docs/FORK-RUNNERS.md.
    // [Claude Sonnet 5.5, 2026-12-12]
    static let extras: [(from: String, to: String)] = [
        ("WhiskyWineVersion.plist", "WhiskyWineVersion.plist"),
    ]

    // The release's renderer folders and where each lands in the runner, in Wine's <arch>-windows layout:
    // x64 is x86_64-windows and x32 is i386-windows. Why renderers/<name>/wine: it is the folder the launch
    // script already reads for Highball's DXMT, and not lib/dxvk, because upstream's DXVK variant lands
    // in any runner that has a lib/dxvk and would then change files nothing loads.
    // DXMT's winemetal.dll is left out: the runner's own copy is byte-for-byte the same, and its unix half
    // (winemetal.so) stays in lib/wine/x86_64-unix as Whisky ships it. [Claude Sonnet 5.5, 2026-12-12]
    static let renderers: [(from: String, to: String, skip: Set<String>)] = [
        ("DXVK", "renderers/dxvk/wine", []),
        ("DXMT", "renderers/dxmt/wine", ["winemetal.dll"]),
    ]

    // Copies each renderer's DLLs into root/<to>/<arch>-windows with Wine's "builtin" marker over the DOS
    // stub (ForkAddons.markBuiltin). Why marked: a variant puts these over Wine's own d3d11/dxgi/d3d10core,
    // Wine loads a DLL from lib/wine only as a builtin when it carries the marker, and the variant check
    // refuses an unmarked one. A missing folder is skipped so a trimmed release still installs.
    // [Claude Sonnet 5.5, 2026-12-12]
    static func layoutRenderers(from libraries: URL, into root: URL) throws {
        let fm = FileManager.default
        for renderer in renderers {
            for (folder, arch) in [("x64", "x86_64-windows"), ("x32", "i386-windows")] {
                let source = libraries.appending(path: "\(renderer.from)/\(folder)")
                guard let names = try? fm.contentsOfDirectory(atPath: source.path(percentEncoded: false)) else { continue }
                let destination = root.appending(path: "\(renderer.to)/\(arch)")
                for name in names.sorted() where name.hasSuffix(".dll") && !renderer.skip.contains(name) {
                    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                    let target = destination.appending(path: name)
                    try fm.copyItem(at: source.appending(path: name), to: target)
                    try ForkAddons.markBuiltin(target)
                }
            }
        }
    }
}

// Whisky's Wine tree copied flat into root (bin, lib, share). Same loader path as CrossOver's Rosetta tool,
// no licence. Its libraries are found through @loader_path rpaths, so no DYLD_* variables are needed.
// [Claude Sonnet 5.5, 2026-12-12]
struct WhiskyRuntime: WineRuntime {
    var kind: RuntimeKind { .whisky }

    func unixLoader(inRoot root: URL) -> URL {
        root.appending(path: "lib/wine/x86_64-unix/wine")
    }

    func layout(root: URL, flavor: CompatTool.Flavor) -> PrefixTools.WineLayout {
        PrefixTools.WineLayout(
            loader: unixLoader(inRoot: root),
            server: root.appending(path: "bin/wineserver"),
            unixDir: root.appending(path: "lib/wine/x86_64-unix")
        )
    }

    func baseEnvironment(root: URL) -> [String: String] {
        ["CX_ROOT": root.path(percentEncoded: false)]
    }

    func accessStatus(root: URL) -> CrossOverLicense.Status {
        CrossOverLicense.Status(licensed: true, detail: "", diagnostic: "whisky: no licence")
    }
}

extension RuntimeKind {
    // Runtimes whose x86_64 loader ships without a signature, so RunnerPatcher signs it fresh (hardened
    // runtime, dyld entitlement) instead of extending CrossOver's. Why a property: one place for the two
    // runtimes, and upstream's line stays one hook. [Claude Sonnet 5.5, 2026-12-12]
    var shipsUnsignedLoader: Bool { self == .highball || self == .whisky }
}

extension RunnerInstaller {
    // Copies the release's Wine tree as the runner root, its DXVK and DXMT DLLs (marked as builtins) into
    // lib/dxvk and lib/dxmt, and the plist, leaving the unpacked download untouched. Same staging and move
    // as the Highball clone.
    // [Claude Sonnet 5.5, 2026-12-12]
    static func clone(fromWhisky libraries: URL, build: RunnerBuild, replacingExisting: Bool = false,
                      runners: URL = SupportPaths.runners) throws -> RunnerBuild {
        let fm = FileManager.default
        let target = runners.appending(path: "\(build.runtime.rawValue)-\(build.id)")
        if !hasClone(forBuild: build.id, runners: runners) || replacingExisting {
            let staging = runners.appending(path: ".\(target.lastPathComponent).new")
            try? fm.removeItem(at: staging)
            try copyPayload(from: libraries.appending(path: "Wine"), to: staging)
            let root = staging.appending(path: SupportPaths.clonedFolder)
            try WhiskyRunner.layoutRenderers(from: libraries, into: root)
            for extra in WhiskyRunner.extras {
                let source = libraries.appending(path: extra.from)
                guard fm.fileExists(atPath: source.path(percentEncoded: false)) else { continue }
                let destination = root.appending(path: extra.to).path(percentEncoded: false)
                var copied = try Shell.run("/bin/cp", ["-c", "-R", source.path(percentEncoded: false), destination])
                if copied.status != 0 {
                    copied = try Shell.run("/bin/cp", ["-R", source.path(percentEncoded: false), destination])
                }
                guard copied.status == 0 else {
                    throw StepFailure(step: step, detail: String(localized: "Copying \(extra.from) failed. \(copied.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"))
                }
            }
            scrubDownloadMarkers(at: root)
            if fm.fileExists(atPath: target.path(percentEncoded: false)) { try fm.removeItem(at: target) }
            try fm.moveItem(at: staging, to: target)
            // An imported D3DMetal comes along as clones, so a reinstall does not lose it
            _ = try? D3DMetalStore.stageWhisky(runnerRoot: target.appending(path: SupportPaths.clonedFolder))
        }
        try verifyClone(build: build, root: target.appending(path: SupportPaths.clonedFolder))
        return build
    }
}

extension RunnerSetup {
    // Whisky: copied out of the unpacked download, then prepared like any runner. [Claude Sonnet 5.5, 2026-12-12]
    static func run(
        fromWhisky libraries: URL,
        build: RunnerBuild,
        replacingExisting: Bool = false,
        report: @Sendable (Phase) -> Void = { _ in }
    ) throws -> Outcome {
        report(.cloning)
        let build = try RunnerInstaller.clone(fromWhisky: libraries, build: build, replacingExisting: replacingExisting)
        return try prepare(build, report: report)
    }
}
