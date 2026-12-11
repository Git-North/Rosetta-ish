// Writes the fork's per-game switches into Proton-ish's own plugin and variant folders, so they show in
// each game's properties in Steam: x87sidecar, Procyon's MoltenVK/DXVK settings, Khronos MoltenVK and
// KosmicKrisp. The launch script's fork block reads NOTPROTON_X87SIDECAR and NOTPROTON_KOSMICKRISP itself,
// because plugin environment is applied after that block runs. Why upstream's plugin system and not new code: it already turns a switch into environment
// variables or a runner variant per game, on every engine, and its checks refuse broken trees. Why
// `requires`: a switch whose add-on isn't downloaded stays hidden. [Claude Opus 5.5, 2026-12-12]

import Foundation

enum ForkPlugins {

    static let fileName = "80-rosetta-ish.conf"

    static var pluginFile: URL { SupportPaths.plugins.appending(path: fileName) }
    static var variantFile: URL { SupportPaths.variants.appending(path: fileName) }

    /// Home-relative, the way the plugin reader resolves `requires`.
    static func homeRelative(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let path = url.path(percentEncoded: false)
        return path.hasPrefix(home) ? "~/" + path.dropFirst(home.count).drop { $0 == "/" } : path
    }

    static func pluginText() -> String {
        let x87 = homeRelative(ForkAddons.x87sidecar.path("x87sidecar"))
        let mvk = homeRelative(ForkAddons.moltenVK.path("libMoltenVK.dylib"))
        let kk = homeRelative(ForkAddons.kosmicKrisp.path("libvulkan_kosmickrisp.dylib"))
        return """
        # Written by Rosetta-ish (Fork/ForkPlugins.swift); rewritten on each start, edits are lost.

        [NOTPROTON_X87SIDECAR]
        label       = x87sidecar
        description = Faster x87 maths for older 32-bit games. Highball runner under Rosetta only.
        requires    = \(x87)
        group       = Rosetta-ish

        [NOTPROTON_KOSMICKRISP]
        label       = KosmicKrisp with DXVK 3 (experimental)
        description = Mesa's Vulkan driver in place of MoltenVK, with upstream DXVK. Highball and Whisky engines only.
        requires    = \(kk)
        variants    = rosettaish-dxvk
        graphics_backends = dxvk
        group       = Rosetta-ish

        [NOTPROTON_MOLTENVK_KHRONOS]
        label       = Khronos MoltenVK
        description = The newest MoltenVK release in place of the engine's own (Procyon's "latest").
        requires    = \(mvk)
        variants    = rosettaish-moltenvk
        group       = Procyon options

        [NOTPROTON_DXVK_ASYNC]
        label       = DXVK async shaders
        description = Builds shaders in the background: less stutter, some effects missing for a moment.
        env         = DXVK_ASYNC=1
        graphics_backends = dxvk
        group       = Procyon options

        [NOTPROTON_MVK_HEAP]
        label       = MoltenVK heaps
        description = MVK_CONFIG_USE_MTLHEAP=2, Procyon's default.
        env         = MVK_CONFIG_USE_MTLHEAP=2
        group       = Procyon options

        [NOTPROTON_MVK_ARGBUF]
        label       = MoltenVK argument buffers
        description = MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS=1.
        env         = MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS=1
        group       = Procyon options

        [NOTPROTON_MVK_UE4]
        label       = Unreal Engine 4 fix
        description = MoltenVK's UE4 workaround, for Unreal Engine 4 games on DXVK.
        env         = MVK_CONFIG_UE4_HACK_ENABLED=1
        env         = NAS_DISABLE_UE4_HACK=0
        group       = Procyon options

        """
    }

    // Absolute paths: the variant reader takes them as they are, and the support folder has a space in it.
    static func variantText() -> String {
        let mvk = ForkAddons.moltenVK.path("tree").path(percentEncoded: false)
        let dxvk = ForkAddons.dxvk.path("tree").path(percentEncoded: false)
        return """
        # Written by Rosetta-ish (Fork/ForkPlugins.swift); rewritten on each start, edits are lost.
        # Each tree holds every engine's layout; a folder only lands where the runner has one.

        [rosettaish-moltenvk]
        src = \(mvk)
        dst = .

        [rosettaish-dxvk]
        src    = \(dxvk)
        dst    = .
        remove = lib/dxvk/x86_64-windows/d3d10.dll
        remove = lib/dxvk/x86_64-windows/d3d10_1.dll
        remove = lib/dxvk/i386-windows/d3d10.dll
        remove = lib/dxvk/i386-windows/d3d10_1.dll

        """
    }

    /// Writes both files when they differ, so an unchanged file keeps its date and variants aren't rebuilt.
    static func write() {
        for (url, text) in [(pluginFile, pluginText()), (variantFile, variantText())] {
            let data = Data(text.utf8)
            guard (try? Data(contentsOf: url)) != data else { continue }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                AppLog.note("Rosetta-ish plugins: \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }
}
