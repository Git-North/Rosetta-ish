// The fork's downloadable add-ons and where each comes from. Every first source is the author's own newest
// GitHub release (the user wants the newest build that works); every later one is a pinned backup.
// Procyon (italomandara/Procyon, GPL-3.0) is pinned at fa0f5055f807; its blob ids come from GitHub's tree
// API on 2026-12-11/12. [Claude Opus 5.5, 2026-12-12]

import Foundation

enum ForkAddons {

    static let procyonBase = "https://raw.githubusercontent.com/italomandara/Procyon/fa0f5055f807/Procyon/Libs/"

    static var all: [ForkAddon] { [x87sidecar, moltenVK, kosmicKrisp, dxvk, metalStream] }

    /// DuolaD/MetalStream (MIT): its sl.interposer.dll and sl.dlss.dll stand in for NVIDIA Streamline's in a
    /// game's folder, so Streamline games keep DLSS Frame Generation under Wine (Streamline drops it for want
    /// of hardware GPU scheduling) and pass it to D3DMetal 4's MetalFX frame interpolator. Used only by the
    /// frame generation switch (ForkPlugins), which puts them in while the game runs and the game's own back
    /// after. [Claude Opus 5.5, 2026-12-13]
    static let metalStream = ForkAddon(
        name: "MetalStream",
        folder: "metalstream",
        files: ["sl.interposer.dll", "sl.dlss.dll", "metalstream.ini"],
        sources: [.latestRelease(repo: "DuolaD/MetalStream", asset: "MetalStream-*")])

    /// athei/x87sidecar (MIT). Why not rosettax87_jit: Highball's Wine (its patch 0012) runs
    /// `<tool> --cooperative <wine> ...`, and only x87sidecar has that mode. The plain build, not
    /// `x87sidecar_entitled`: cooperative mode needs no entitlements and no password. Backup: Highball's own
    /// build of v1.9.0.
    static let x87sidecar = ForkAddon(
        name: "x87sidecar",
        folder: "x87sidecar",
        files: ["x87sidecar"],
        sources: [
            .latestRelease(repo: "athei/x87sidecar", asset: "x87sidecar.tar.xz"),
            .pinnedArchive(
                label: "gauthierpiarrette/highball-engine (backup)", version: "v1.9.0",
                file: "x87sidecar-v1.9.0-20261103T004206Z.tar.xz",
                sha256: "12dd02f17f32e212b9cfa1d321922cf883cbcbf64155bea01c1342f93c5b64d8",
                base: URL(string: "https://github.com/gauthierpiarrette/highball-engine/releases/download/x87sidecar-v1.9.0-20261103T004206Z/")!),
        ])

    /// KhronosGroup/MoltenVK (Apache-2.0), the plain macOS build (not the private-API one), swapped in per
    /// game by a runner variant, as Procyon's "latest" MoltenVK does. Why a variant and not CrossOver's
    /// CX_LIBVULKAN: CrossOver 27 no longer reads that variable, and a variant works on every engine. One tree
    /// for both layouts, CrossOver's lib/<arch>/ and Highball's frameworks/: a variant only copies a folder
    /// where the runner has one of the same name. Highball's own is already 1.4.2 with three fixes, so this
    /// mostly helps CrossOver.
    static let moltenVK = ForkAddon(
        name: "MoltenVK",
        folder: "moltenvk",
        files: ["libMoltenVK.dylib"],
        sources: [
            .latestRelease(repo: "KhronosGroup/MoltenVK", asset: "MoltenVK-macos.tar"),
            .gitBlobs(label: "italomandara/Procyon (backup)", version: "fa0f5055f807", files: [
                .init(file: "libMoltenVK.dylib", gitBlob: "3887c49dd3c34f83fb2d16440d89278981b15c20",
                      url: URL(string: procyonBase + "libMoltenVK-latest.dylib")!),
            ]),
        ],
        arrange: { staged in
            try place(staged.appending(path: "libMoltenVK.dylib"),
                      at: ["tree/lib/x86_64/libMoltenVK.dylib", "tree/lib/aarch64/libMoltenVK.dylib",
                           "tree/frameworks/libMoltenVK.dylib"], in: staged)
        })

    /// Mesa's KosmicKrisp Vulkan driver, built for x86_64 because Highball's and Whisky's Wine run under
    /// Rosetta and cannot load an arm64 library (Homebrew's Mesa is arm64 only). No author publishes an
    /// x86_64 build, so the first source is our own build of current Mesa (packaging/kosmickrisp: Nix, then
    /// package.sh): the Khronos loader, the driver, its helper dylibs and an ICD json, on the rolling release
    /// tag `kosmickrisp-latest` of this fork's repo. Why a loader and json: Wine cannot load the driver
    /// directly, it exports only vk_icd* and no vkGetInstanceProcAddr. The last resort is Procyon's lone driver
    /// (2026-04-07; Procyon left its own KosmicKrisp option switched off), which has no loader, so the launch
    /// script falls back to pointing Wine at it directly. [Claude Sonnet 5.5, 2026-12-12]
    static let kosmicKrisp = ForkAddon(
        name: "KosmicKrisp",
        folder: "kosmickrisp",
        files: ["libvulkan.1.dylib", "libvulkan_kosmickrisp.dylib", "kosmickrisp_icd.json"],
        sources: [
            .taggedRelease(repo: "Git-North/Rosetta-ish", tag: "kosmickrisp-latest", asset: "kosmickrisp-x86_64.tar.xz"),
            .gitBlobs(label: "italomandara/Procyon", version: "fa0f5055f807", files: [
                .init(file: "libvulkan_kosmickrisp.dylib", gitBlob: "b2644ca32df2e52681e787fd94af4d9330b4fda3",
                      url: URL(string: procyonBase + "libvulkan_kosmickrisp.dylib")!),
            ]),
        ],
        ready: ["libvulkan_kosmickrisp.dylib"],
        wholeFolder: true)

    static let dxvkDLLs = ["d3d9.dll", "d3d10core.dll", "d3d11.dll", "dxgi.dll"]

    /// Upstream DXVK (doitsujin/dxvk, zlib licence), only for KosmicKrisp: 2.x and later need Vulkan 1.3
    /// features MoltenVK lacks, so on MoltenVK the engines keep their own 1.10.3. One tree for CrossOver's
    /// lib/dxvk and Highball's frameworks/renderer/dxvk/wine, both in Wine's <arch>-windows layout.
    static let dxvk = ForkAddon(
        name: "DXVK",
        folder: "dxvk",
        files: dxvkDLLs.flatMap { ["x64/\($0)", "x32/\($0)"] },
        sources: [.latestRelease(repo: "doitsujin/dxvk", asset: "dxvk-*")],
        arrange: { staged in
            for dll in dxvkDLLs {
                for (from, arch) in [("x64", "x86_64-windows"), ("x32", "i386-windows")] {
                    try place(staged.appending(path: "\(from)/\(dll)"),
                              at: ["tree/lib/dxvk/\(arch)/\(dll)", "tree/frameworks/renderer/dxvk/wine/\(arch)/\(dll)"],
                              in: staged)
                    try markBuiltin(staged.appending(path: "tree/lib/dxvk/\(arch)/\(dll)"))
                    try markBuiltin(staged.appending(path: "tree/frameworks/renderer/dxvk/wine/\(arch)/\(dll)"))
                }
            }
        })

    // Writes winebuild's "Wine builtin DLL" marker over the DOS stub at 0x40, as Gcenx's -builtin DXVK
    // builds carry it. Why: the engines load these folders as builtins, and the variant check refuses a
    // DLL without the marker because Wine would load it as native and fail. Only the stub is touched; the
    // PE header must start past the marker, or the file is refused. Why the NUL: Wine compares its
    // 17-byte signature, terminator included, so a DLL whose DOS-stub text ran on past 0x50 (mingw's
    // does) was ignored as "not a builtin" with the 16 bytes alone. [Claude Sonnet 5.5, 2026-12-12]
    static func markBuiltin(_ dll: URL) throws {
        let marker = Data("Wine builtin DLL\0".utf8)
        var data = try Data(contentsOf: dll)
        guard data.count > 0x40 + marker.count, data[0] == 0x4D, data[1] == 0x5A else {
            throw StepFailure(step: dxvk.step, detail: String(localized: "\(dll.lastPathComponent) is not a Windows DLL."))
        }
        let peStart = data[0x3C..<0x40].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard peStart >= 0x40 + marker.count else {
            throw StepFailure(step: dxvk.step, detail: String(localized: "\(dll.lastPathComponent) has no room for Wine's builtin marker."))
        }
        data.replaceSubrange(0x40..<(0x40 + marker.count), with: marker)
        try data.write(to: dll)
    }

    // APFS clones, so each extra copy costs no disk space.
    static func place(_ file: URL, at paths: [String], in staged: URL) throws {
        let fm = FileManager.default
        for path in paths {
            let target = staged.appending(path: path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: file, to: target)
        }
    }
}
