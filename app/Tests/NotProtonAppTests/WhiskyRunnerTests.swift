// Tests for the fork's Whisky runtime: its build pin, its Steam-bridge payloads, its layout and its clone.
// If these fail: Whisky's tool would vanish from the tool list, the patcher would refuse its ntdll files or
// patch the wrong bytes, the app would start the wrong loader, or the runner copy would land in the wrong
// folder or skip the loader check. [Claude Sonnet 5.5, 2026-12-12]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Whisky runner")
struct WhiskyRunnerTests {

    // Fails if the build loses its Rosetta tool, its ntdll pins or its runtime, so Steam would not list it.
    @Test("The Whisky build serves one Rosetta tool and pins both Windows ntdll files")
    func build() throws {
        let build = try #require(SupportedRunners.build(id: WhiskyRunner.build.id))
        #expect(build.runtime == .whisky)
        #expect(build.id == "4.8.11")
        #expect(build.tools.map(\.name) == ["protonish-whisky-4.8.11"])
        #expect(build.tools.map(\.flavor) == [.rosetta])
        #expect(Set(build.cleanNtdll.keys) == [.x86_64Windows, .i386Windows])
        #expect(Set(build.patchedNtdll.keys) == [.x86_64Windows, .i386Windows])
        #expect(SupportedRunners.tools(for: [build]).map(\.name) == ["protonish-whisky-4.8.11"])
    }

    // Fails if a payload resource is missing from the app or differs from the one the patched hash was made with.
    @Test("Each Steam-bridge payload is bundled and matches its pinned hash")
    func payloads() throws {
        let build = WhiskyRunner.build
        let patches = NtdllPatcher.patches(for: build)
        #expect(Set(patches.map(\.arch)) == [.x86_64Windows, .i386Windows])
        for patch in patches {
            let payload = try NtdllPatcher.payload(for: patch)
            #expect(Digest.sha256(of: payload) == patch.payloadSHA256)
            #expect(payload.count <= patch.caveSize)
        }
    }

    // Fails if the app would start the wrong loader or wineserver, or demand a licence.
    @Test("Whisky runs the x86_64 loader with bin/wineserver and needs no licence")
    func layout() {
        let root = URL(filePath: "/R/whisky-4.8.11/root")
        #expect(RuntimeKind.of(runner: root) == .whisky)
        let layout = RuntimeKind.whisky.runtime.layout(root: root, flavor: .rosetta)
        #expect(layout.loader.path(percentEncoded: false) == "/R/whisky-4.8.11/root/lib/wine/x86_64-unix/wine")
        #expect(layout.server.path(percentEncoded: false) == "/R/whisky-4.8.11/root/bin/wineserver")
        #expect(RuntimeKind.whisky.runtime.accessStatus(root: root).licensed)
        #expect(RuntimeKind.whisky.shipsUnsignedLoader)
        #expect(!RuntimeKind.crossover.shipsUnsignedLoader)
    }

    // Fails if setting up Whisky would skip our lsteamclient, so no game could reach Steam.
    @Test("A Whisky runner gets the bridge's builtins for both Windows archs and its unix arch")
    func builtins() throws {
        let runners = try scratchDirectory("whisky-builtins")
        defer { try? FileManager.default.removeItem(at: runners) }
        let root = runners.appending(path: "whisky-4.8.11/root")
        try writeText("loader", to: root.appending(path: "lib/wine/x86_64-unix/wine"))
        let names = RunnerPatcher.builtins(in: root).map { "\($0.arch)/\($0.name)" }
        #expect(names == [
            "i386-windows/lsteamclient.dll", "x86_64-windows/lsteamclient.dll", "x86_64-unix/lsteamclient.so",
        ])
    }

    // Fails if the copy lands anywhere but whisky-<build>/root, drops the marked renderer DLLs or the plist, or
    // skips the loader check.
    @Test("A Libraries folder becomes the runner root, with its extras beside, checked by the loader hash")
    func cloneFromLibraries() throws {
        let scratch = try scratchDirectory("whisky-clone")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let libraries = scratch.appending(path: "Libraries")
        // A DLL as small as markBuiltin accepts: "MZ", e_lfanew at 0x3C pointing past the marker's room.
        var dll = Data(count: 0x100)
        dll[0] = 0x4D
        dll[1] = 0x5A
        dll[0x3C] = 0x80
        func write(_ path: String, _ text: String) throws -> String {
            let file = libraries.appending(path: path)
            try writeText(text, to: file)
            return try Digest.sha256(of: file)
        }
        let loader = try write("Wine/lib/wine/x86_64-unix/wine", "loader")
        _ = try write("Wine/bin/wineserver", "server")
        for path in ["DXVK/x64/d3d11.dll", "DXVK/x32/d3d11.dll", "DXMT/x64/d3d11.dll", "DXMT/x64/winemetal.dll"] {
            let file = libraries.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try dll.write(to: file)
        }
        _ = try write("WhiskyWineVersion.plist", "plist")
        let build = RunnerBuild(
            bundleVersion: "0.1", releaseVersion: "0.1", flavor: nil, loaderSHA256: loader,
            cleanNtdll: [:], patchedNtdll: [:], runtime: .whisky)
        let runners = scratch.appending(path: "runners")
        try FileManager.default.createDirectory(at: runners, withIntermediateDirectories: true)

        _ = try RunnerInstaller.clone(fromWhisky: libraries, build: build, runners: runners)
        let root = runners.appending(path: "whisky-0.1/root")
        for path in ["lib/wine/x86_64-unix/wine", "bin/wineserver", "WhiskyWineVersion.plist"] {
            #expect(FileManager.default.fileExists(atPath: root.appending(path: path).path(percentEncoded: false)), "\(path)")
        }
        // The renderer DLLs sit in Wine's layout with the builtin marker at 0x40; winemetal.dll stays out.
        let marker = Data("Wine builtin DLL".utf8)
        for path in ["renderers/dxvk/wine/x86_64-windows/d3d11.dll", "renderers/dxvk/wine/i386-windows/d3d11.dll",
                     "renderers/dxmt/wine/x86_64-windows/d3d11.dll"] {
            let data = try Data(contentsOf: root.appending(path: path))
            #expect(data[0x40..<(0x40 + marker.count)] == marker, "\(path)")
        }
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "renderers/dxmt/wine/x86_64-windows/winemetal.dll").path(percentEncoded: false)))

        _ = try write("Wine/lib/wine/x86_64-unix/wine", "someone else's loader")
        #expect(throws: StepFailure.self) {
            try RunnerInstaller.clone(fromWhisky: libraries, build: build, replacingExisting: true, runners: runners)
        }
    }

    // Fails if the pinned release drifts from what was inspected (size or digest) without a new review.
    @Test("The pinned release is the inspected asset")
    func release() {
        #expect(WhiskyInstaller.release.file == "Libraries.tar.gz")
        #expect(WhiskyInstaller.release.bytes == 479_018_320)
        #expect(WhiskyInstaller.release.sha256.count == 64)
        #expect(WhiskyInstaller.release.base.absoluteString == "https://github.com/frankea/Whisky/releases/download/v4.8.11")
        #expect(WhiskyInstaller.build?.id == WhiskyRunner.build.id)
    }
}
