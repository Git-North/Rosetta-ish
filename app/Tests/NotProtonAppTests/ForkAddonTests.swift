// Tests for the fork's add-on downloads and plugin files, offline parts only. If these fail: a good backup
// would be refused (blob id), DXVK's x64/x32 files would be mixed up or not found, a versioned release asset
// would be missed, DXVK's DLLs would be refused by the variant check (builtin marker), or a game's switch
// would be missing in Steam, or KosmicKrisp's helper dylibs would be left behind (whole-folder collect). [Claude Opus 5.5, Claude Sonnet 5.5, 2026-12-12]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Fork add-ons")
struct ForkAddonTests {

    @Test("The git blob id matches git hash-object")
    func gitBlobID() {
        #expect(ForkAddon.gitBlobID(of: Data("hello\n".utf8)) == "ce013625030ba8dba906f756967f9e9ca394464a")
    }

    @Test("A versioned asset matches by prefix, a plain one only exactly")
    func assetMatch() {
        #expect(ForkAddon.asset("dxvk-3.2.1.tar.gz", matches: "dxvk-*"))
        #expect(!ForkAddon.asset("dxvk-native-3.2.1-steamrt-sniper.tar.gz.sig", matches: "dxvk-*"))
        #expect(ForkAddon.asset("x87sidecar.tar.xz", matches: "x87sidecar.tar.xz"))
        #expect(!ForkAddon.asset("x87sidecar_entitled.tar.xz", matches: "x87sidecar.tar.xz"))
    }

    @Test("Files are found by name or by folder, each lands in its own place, and a missing one is refused")
    func collect() throws {
        let work = try scratchDirectory("forkaddon")
        defer { try? FileManager.default.removeItem(at: work) }
        let fm = FileManager.default
        let root = work.appending(path: "unpacked/dxvk-3.2.1")
        for arch in ["x64", "x32"] {
            try fm.createDirectory(at: root.appending(path: arch), withIntermediateDirectories: true)
            try Data(arch.utf8).write(to: root.appending(path: "\(arch)/d3d11.dll"))
        }
        let addon = ForkAddon(name: "t", folder: "t", files: ["x64/d3d11.dll", "x32/d3d11.dll", "dxgi.dll"], sources: [])
        let staged = work.appending(path: "staged")
        try fm.createDirectory(at: staged, withIntermediateDirectories: true)
        #expect(throws: StepFailure.self) { try addon.collect(from: work.appending(path: "unpacked"), into: staged) }
        #expect(!fm.fileExists(atPath: staged.appending(path: "x64/d3d11.dll").path(percentEncoded: false)))

        try Data("g".utf8).write(to: root.appending(path: "x64/dxgi.dll"))
        try addon.collect(from: work.appending(path: "unpacked"), into: staged)
        #expect(try String(contentsOf: staged.appending(path: "x64/d3d11.dll"), encoding: .utf8) == "x64")
        #expect(try String(contentsOf: staged.appending(path: "x32/d3d11.dll"), encoding: .utf8) == "x32")
        #expect(fm.isExecutableFile(atPath: staged.appending(path: "dxgi.dll").path(percentEncoded: false)))
    }

    @Test("A whole-folder add-on takes the named files and their neighbours, and nothing from other folders")
    func collectWholeFolder() throws {
        let work = try scratchDirectory("forkaddon-whole")
        defer { try? FileManager.default.removeItem(at: work) }
        let fm = FileManager.default
        let root = work.appending(path: "unpacked/kosmickrisp")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: work.appending(path: "unpacked/other"), withIntermediateDirectories: true)
        for name in ["libvulkan.1.dylib", "libxcb.1.dylib", "kosmickrisp_icd.json"] {
            try Data(name.utf8).write(to: root.appending(path: name))
        }
        try Data("x".utf8).write(to: work.appending(path: "unpacked/other/stray.dylib"))
        let addon = ForkAddon(
            name: "t", folder: "t", files: ["libvulkan.1.dylib", "kosmickrisp_icd.json"], sources: [], wholeFolder: true)
        let staged = work.appending(path: "staged")
        try fm.createDirectory(at: staged, withIntermediateDirectories: true)
        try addon.collect(from: work.appending(path: "unpacked"), into: staged)
        #expect(fm.fileExists(atPath: staged.appending(path: "libxcb.1.dylib").path(percentEncoded: false)))
        #expect(fm.fileExists(atPath: staged.appending(path: "kosmickrisp_icd.json").path(percentEncoded: false)))
        #expect(!fm.fileExists(atPath: staged.appending(path: "stray.dylib").path(percentEncoded: false)))
    }

    @Test("The builtin marker goes over the DOS stub, and a DLL with no room for it is refused")
    func markBuiltin() throws {
        let work = try scratchDirectory("forkaddon-pe")
        defer { try? FileManager.default.removeItem(at: work) }
        var pe = Data(count: 0x100)
        pe[0] = 0x4D; pe[1] = 0x5A; pe[0x3C] = 0x80
        // mingw's DOS-stub text runs through 0x50; the marker's NUL must clear it or Wine ignores the DLL.
        pe[0x50] = 0x69
        let good = work.appending(path: "good.dll")
        try pe.write(to: good)
        try ForkAddons.markBuiltin(good)
        let marked = try Data(contentsOf: good)
        #expect(marked[0x40..<0x51] == Data("Wine builtin DLL\0".utf8))
        #expect(marked.count == 0x100 && marked[0x3C] == 0x80)

        pe[0x3C] = 0x4F
        let tight = work.appending(path: "tight.dll")
        try pe.write(to: tight)
        #expect(throws: StepFailure.self) { try ForkAddons.markBuiltin(tight) }
    }

    @Test("The release API's tag and asset fields decode")
    func decode() throws {
        let json = """
        {"tag_name":"v1.9.1","assets":[{"name":"x87sidecar.tar.xz","digest":"sha256:e18d",
        "browser_download_url":"https://github.com/athei/x87sidecar/releases/download/v1.9.1/x87sidecar.tar.xz"}]}
        """
        let release = try JSONDecoder().decode(ForkAddon.Release.self, from: Data(json.utf8))
        #expect(release.tagName == "v1.9.1")
        #expect(release.assets.first?.digest == "sha256:e18d")
    }

    @Test("Every switch is in the plugin file and every variant it names is described")
    func pluginFiles() {
        let plugins = ForkPlugins.pluginText()
        let variants = ForkPlugins.variantText()
        for key in ["NOTPROTON_X87SIDECAR", "NOTPROTON_KOSMICKRISP", "NOTPROTON_MOLTENVK_KHRONOS",
                    "NOTPROTON_DXVK_ASYNC", "NOTPROTON_MVK_HEAP", "NOTPROTON_MVK_ARGBUF", "NOTPROTON_MVK_UE4"] {
            #expect(plugins.contains("[\(key)]"))
        }
        for name in ["rosettaish-moltenvk", "rosettaish-dxvk"] {
            #expect(plugins.contains("variants    = \(name)"))
            #expect(variants.contains("[\(name)]"))
        }
    }

    // Fails if a Whisky renderer switch or variant is dropped or loses its build pin, so Whisky's DXVK and
    // DXMT would stop following the Graphics dropdown, or a variant would overwrite Wine files unpinned.
    @Test("Whisky's DXVK and DXMT each have a switch and a variant that lands in lib/wine for its build")
    func whiskyRendererPlugins() {
        let plugins = ForkPlugins.pluginText()
        let variants = ForkPlugins.variantText()
        for (key, backend, name, folder) in [
            ("NOTPROTON_WHISKY_DXVK", "dxvk", "rosettaish-whisky-dxvk", "renderers/dxvk/wine"),
            ("NOTPROTON_WHISKY_DXMT", "dxmt", "rosettaish-whisky-dxmt", "renderers/dxmt/wine"),
            ("NOTPROTON_WHISKY_D3DMETAL", "d3dmetal", "rosettaish-whisky-d3dmetal", "renderers/d3dmetal/wine"),
        ] {
            #expect(plugins.contains("[\(key)]"))
            #expect(plugins.contains("variants    = \(name)"))
            #expect(plugins.contains("graphics_backends = \(backend)"))
            let block = variants.components(separatedBy: "[\(name)]").last?.components(separatedBy: "\n\n").first ?? ""
            #expect(block.contains("dst     = lib/wine"))
            #expect(block.contains("build   = \(WhiskyRunner.build.id)"))
            #expect(block.contains("\(folder)\n"))
        }
    }
}
