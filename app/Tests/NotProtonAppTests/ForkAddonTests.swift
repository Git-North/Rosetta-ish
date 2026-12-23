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
        // MetalStream's zip, never its debug symbols [Claude Opus 5.5, 2026-12-13]
        #expect(ForkAddon.asset("MetalStream-26.10.23.zip", matches: "MetalStream-*"))
        #expect(!ForkAddon.asset("MetalStream-26.10.23-debug-symbols.zip", matches: "MetalStream-*"))
        #expect(!ForkAddon.asset("SHA256SUMS", matches: "MetalStream-*"))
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
                    "NOTPROTON_DXVK_ASYNC", "NOTPROTON_MVK_HEAP", "NOTPROTON_MVK_ARGBUF", "NOTPROTON_MVK_UE4",
                    "NOTPROTON_FRAMEGEN"] {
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
    // Fails if the frame generation switch reaches Highball (whose own D3DM_NVNGX_PATH it would override), loses
    // DLSS or the NGX path, or its hook is not run before and after the game. [Claude Opus 5.5, 2026-12-13]
    @Test("The frame generation switch is Whisky and D3DMetal only, turns DLSS on and runs its hook around the game")
    func frameGenPlugin() {
        let block = ForkPlugins.pluginText().components(separatedBy: "[NOTPROTON_FRAMEGEN]").last?
            .components(separatedBy: "\n\n").first ?? ""
        let hook = ForkPlugins.homeRelative(ForkPlugins.frameGenHook)
        for line in ["env         = D3DM_ENABLE_METALFX=1", #"env         = D3DM_NVNGX_PATH=C:\rosettaish\ngx"#,
                     "prelaunch   = \(hook)", "postexit    = \(hook)", "requires    = \(hook)",
                     "graphics_backends = d3dmetal", "tools       = protonish-whisky-*"] {
            #expect(block.contains(line), "\(line)")
        }
        #expect(!ForkPlugins.frameGenHook.lastPathComponent.hasSuffix(".conf"), "the plugin reader would take the hook for a plugin")
    }

    // Fails if the hook leaves a game's Streamline files replaced after it quits, overwrites a backup, puts
    // MetalStream where there is no Streamline, or does not undo a crashed run. [Claude Opus 5.5, 2026-12-13]
    @Test("The hook swaps MetalStream into Streamline folders before the game and puts the game's files back after")
    func frameGenHook() throws {
        let scratch = try scratchDirectory("framegen")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let fm = FileManager.default
        func write(_ text: String, _ path: String) throws {
            let url = scratch.appending(path: path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func read(_ path: String) -> String? { try? String(contentsOf: scratch.appending(path: path), encoding: .utf8) }
        for name in ["sl.interposer.dll", "sl.dlss.dll", "metalstream.ini"] { try write("ours \(name)", "addon/\(name)") }
        try write("bridge", "renderer/wine/x86_64-windows/nvngx-on-metalfx.dll")
        try write("game interposer", "game/bin/sl.interposer.dll")
        try write("game dlss", "game/bin/sl.dlss.dll")
        try write("other", "game/other/readme.txt")
        try fm.createDirectory(at: scratch.appending(path: "data/pfx"), withIntermediateDirectories: true)
        try write(ForkPlugins.frameGenHookText(addon: scratch.appending(path: "addon"),
                                               renderer: scratch.appending(path: "renderer/wine")), "hook.sh")
        func run(_ mode: String) throws -> String {
            let out = try Shell.run("/bin/sh", [scratch.appending(path: "hook.sh").path(percentEncoded: false), mode], environment: [
                "HOME": scratch.path(percentEncoded: false), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "STEAM_COMPAT_INSTALL_PATH": scratch.appending(path: "game").path(percentEncoded: false),
                "STEAM_COMPAT_DATA_PATH": scratch.appending(path: "data").path(percentEncoded: false),
            ])
            #expect(out.status == 0, "\(out.stdout)\(out.stderr)")
            return out.stdout + out.stderr
        }
        _ = try run("prelaunch")
        #expect(read("game/bin/sl.interposer.dll") == "ours sl.interposer.dll")
        #expect(read("game/bin/sl.dlss.dll") == "ours sl.dlss.dll")
        #expect(read("game/bin/sl.interposer.dll.rosettaish-orig") == "game interposer")
        #expect(read("game/bin/metalstream.ini") == "ours metalstream.ini")
        #expect(read("game/other/sl.interposer.dll") == nil)
        #expect(read("data/pfx/drive_c/rosettaish/ngx/_nvngx.dll") == "bridge")
        #expect(read("data/pfx/drive_c/rosettaish/ngx/nvngx.dll") == "bridge")
        // A second prelaunch (after a crash) keeps the game's backup, not ours
        _ = try run("prelaunch")
        #expect(read("game/bin/sl.interposer.dll.rosettaish-orig") == "game interposer")
        _ = try run("postexit")
        #expect(read("game/bin/sl.interposer.dll") == "game interposer")
        #expect(read("game/bin/sl.dlss.dll") == "game dlss")
        #expect(read("game/bin/sl.interposer.dll.rosettaish-orig") == nil)
        #expect(read("game/bin/metalstream.ini") == nil)
        #expect(read("data/rosettaish-metalstream.list") == nil)

        // Fails if an add-on update while the files are in leaves MetalStream in the game, if a crash followed by
        // a Steam update puts the older game file back, or if another mod's .orig is used as our backup.
        // [Claude Opus 5.6, 2026-12-22]
        try write("another mod's backup", "game/bin/sl.interposer.dll.orig")
        _ = try run("prelaunch")
        for name in ["sl.interposer.dll", "sl.dlss.dll", "metalstream.ini"] { try write("newer \(name)", "addon/\(name)") }
        _ = try run("postexit")
        #expect(read("game/bin/sl.interposer.dll") == "game interposer")
        #expect(read("game/bin/sl.dlss.dll") == "game dlss")
        #expect(read("game/bin/metalstream.ini") == nil)
        _ = try run("prelaunch")
        try write("updated interposer", "game/bin/sl.interposer.dll")
        _ = try run("prelaunch")
        #expect(read("game/bin/sl.interposer.dll") == "newer sl.interposer.dll")
        _ = try run("postexit")
        #expect(read("game/bin/sl.interposer.dll") == "updated interposer")
        #expect(read("game/bin/sl.interposer.dll.rosettaish-orig") == nil)
        #expect(read("game/bin/sl.interposer.dll.orig") == "another mod's backup")
        // A list from before the checksums still restores
        try write("game dlss", "game/bin/sl.dlss.dll.orig")
        try write("newer sl.dlss.dll", "game/bin/sl.dlss.dll")
        try write("swap \(scratch.appending(path: "game/bin/sl.dlss.dll").path(percentEncoded: false))\n", "data/rosettaish-metalstream.list")
        _ = try run("postexit")
        #expect(read("game/bin/sl.dlss.dll") == "game dlss")
    }

    // Answers every request to *.invalid from a table, so an install runs without the network.
    // [Claude Opus 5.6, 2026-12-22]
    private final class Canned: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host()?.hasSuffix(".invalid") == true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let up = request.url!.host() == "up.invalid"
            client?.urlProtocol(self, didReceive: HTTPURLResponse(
                url: request.url!, statusCode: up ? 200 : 404, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(up ? request.url!.lastPathComponent.utf8 : "".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    // A one-file source: "up" serves the file's own name as its content, "down" answers 404.
    private func source(_ label: String, _ host: String, _ content: String) -> ForkAddon.Source {
        .gitBlobs(label: label, version: "1", files: [.init(
            file: "tool", gitBlob: ForkAddon.gitBlobID(of: Data(content.utf8)), url: URL(string: "https://\(host).invalid/\(content)")!)])
    }

    // Fails if an update loses the user's switch, keeps files of the old version, leaves a broken add-on behind when
    // a download or its layout step fails, or does not say that a backup copy was used. [Claude Opus 5.6, 2026-12-22]
    @Test("An update swaps the whole folder, keeps the switch, and a failed one changes nothing")
    func install() async throws {
        let work = try scratchDirectory("forkaddon-install")
        defer { try? FileManager.default.removeItem(at: work) }
        let session = PinnedDownload.session(deadline: 10, protocols: [Canned.self])
        func addon(_ sources: [ForkAddon.Source], arrange: (@Sendable (URL) throws -> Void)? = nil) -> ForkAddon {
            ForkAddon(name: "t", folder: "t", files: ["tool"], sources: sources, arrange: arrange, root: work.appending(path: "addons"))
        }
        func contents() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: work.appending(path: "addons/t").path(percentEncoded: false))) ?? []).sorted()
        }
        func tool() -> String? { try? String(contentsOf: work.appending(path: "addons/t/tool"), encoding: .utf8) }

        let first = addon([source("new", "up", "one"), source("backup", "up", "old")])
        let got = try await first.install(session: session)
        #expect(tool() == "one" && first.installed == got && !first.isBackup(got))
        #expect(contents() == ["source.json", "tool"])

        try first.setEnabled(true)
        try writeText("stale", to: first.path("left-over"))
        _ = try await addon([source("new", "up", "two")]).install(session: session)
        #expect(tool() == "two" && first.isEnabled)
        #expect(contents() == ["enabled", "source.json", "tool"])

        for broken in [addon([source("new", "down", "three")]),
                       addon([source("new", "up", "three")], arrange: { _ in throw StepFailure(step: "t", detail: "layout") })] {
            await #expect(throws: StepFailure.self) { try await broken.install(session: session) }
            #expect(tool() == "two" && first.isEnabled)
            #expect(contents() == ["enabled", "source.json", "tool"])
        }

        let fallback = addon([source("new", "down", "three"), source("backup", "up", "old")])
        let backup = try await fallback.install(session: session)
        #expect(tool() == "old" && fallback.isBackup(backup) && first.isEnabled)
    }

    // Fails if an add-on is listed without a description, or with another one's, as MetalStream had DXVK's.
    // [Claude Opus 5.6, 2026-12-22]
    @Test("Every add-on has its own description")
    @MainActor func descriptions() {
        let texts = ForkAddons.all.map(ForkAddonsSection.about)
        #expect(!texts.contains(""))
        #expect(Set(texts).count == texts.count)
    }
}
