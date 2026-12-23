// Tests for the engine install that leaves Apple's D3DMetal out. If these fail, a Highball engine can again
// land with D3DMetal on disk, an engine can lose a file that is not Apple's, a second install can bring the
// files back, or an engine's record can keep pointing at a temporary copy. The archives here are built from
// fake files shaped like Sikarugir's Template; no Apple file is involved, and nothing touches the network.
// [Claude Sonnet 5.5, 2026-12-23]

import CryptoKit
import Foundation
import HighballKit
import Testing

@testable import HighballEnvCore

@Suite("Highball engines install without D3DMetal")
struct D3DMetalFilterTests {

    private let frameworks = "T.app/Contents/Frameworks"

    private func tar(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func sha(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    private func listing(_ archive: URL) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tf", archive.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// A Template-shaped archive: ordinary libraries and renderers, plus Apple's folder, the link to it and a
    /// stray file in the name of D3DMetal (when `hidden`), the way a later Template might lay it out.
    private func template(in work: URL, hidden: Bool = false) throws -> URL {
        let fm = FileManager.default
        let root = work.appending(path: "payload")
        let top = root.appending(path: frameworks)
        for folder in ["renderer/dxmt/wine/x86_64-windows", "renderer/d3dmetal/external/D3DMetal.framework/Versions/A",
                       "renderer/d3dmetal/wine/x86_64-windows", "renderer/dxvk/wine"] {
            try fm.createDirectory(at: top.appending(path: folder), withIntermediateDirectories: true)
        }
        try Data("lib".utf8).write(to: top.appending(path: "libfoo.1.dylib"))
        try fm.createSymbolicLink(atPath: top.appending(path: "libfoo.dylib").path, withDestinationPath: "libfoo.1.dylib")
        try Data("dxmt".utf8).write(to: top.appending(path: "renderer/dxmt/wine/x86_64-windows/d3d11.dll"))
        try Data("dxvk".utf8).write(to: top.appending(path: "renderer/dxvk/wine/d3d11.dll"))
        try Data("apple".utf8).write(to: top.appending(path: "renderer/d3dmetal/external/libd3dshared.dylib"))
        try Data("apple".utf8).write(to: top.appending(path: "renderer/d3dmetal/external/D3DMetal.framework/Versions/A/D3DMetal"))
        try Data("apple".utf8).write(to: top.appending(path: "renderer/d3dmetal/wine/x86_64-windows/d3d12.dll"))
        try Data("licence".utf8).write(to: top.appending(path: "renderer/d3dmetal/License.rtf"))
        try fm.createSymbolicLink(atPath: top.appending(path: "renderer/apple_gptk").path, withDestinationPath: "d3dmetal")
        if hidden { try Data("odd".utf8).write(to: top.appending(path: "renderer/dxvk/D3DMetal-extra.txt")) }
        let archive = work.appending(path: "Template.tar.xz")
        try tar(["-cJf", archive.path, "-C", root.path, "T.app"])
        return archive
    }

    private func scratch() throws -> URL {
        let work = FileManager.default.temporaryDirectory.appending(path: "hb-filter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return work
    }

    private func manifest(archive: URL, sha256: String? = nil, in work: URL) throws -> URL {
        let json: [String: Any] = [
            "id": "x64-test-r1", "displayName": "Test engine", "arch": "x86_64", "minMacOS": "14.0",
            "components": ["runtime": [
                "kind": "runtime", "url": archive.absoluteString, "sha256": try sha256 ?? sha(archive),
                "extract": ["subpath": frameworks, "into": "frameworks"],
            ]],
        ]
        let url = work.appending(path: "x64-test-r1.json")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        return url
    }

    private func exists(_ url: URL) -> Bool {
        // lstat, not stat: a link to a folder that is gone must still count as there
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private func everythingUnder(_ url: URL) -> [String] {
        (FileManager.default.enumerator(atPath: url.path)?.allObjects as? [String]) ?? []
    }

    @Test("The copy drops Apple's folder and its link and keeps every other entry as it was")
    func copyKeepsTheRest() throws {
        let work = try scratch()
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = try template(in: work)
        let copy = try D3DMetalFilter.copy(archive, withoutD3DMetalInto: work.appending(path: "out"))
        let before = try listing(archive), after = try listing(copy)
        #expect(D3DMetalFilter.leftovers(in: after).isEmpty)
        #expect(!D3DMetalFilter.leftovers(in: before).isEmpty)
        #expect(after == before.filter { D3DMetalFilter.leftovers(in: [$0]).isEmpty })
        #expect(after.contains("\(frameworks)/libfoo.dylib"))
        #expect(after.contains("\(frameworks)/renderer/dxmt/wine/x86_64-windows/d3d11.dll"))
    }

    @Test("What the install writes holds nothing of D3DMetal, not even for a moment, and nothing else is lost")
    func installWritesNoD3DMetal() async throws {
        let work = try scratch()
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = try template(in: work)
        let home = work.appending(path: "Highball")
        let id = try await EngineInstall.install(manifest: try manifest(archive: archive, in: work), acceptD3DMetal: false,
                                                 paths: HighballPaths(home: home)) { _ in }
        #expect(id == "x64-test-r1")
        let engine = home.appending(path: "engines/x64-test-r1")
        // Everything the install unpacked sits in the staging folder first; the scratch folders are gone, so the
        // engine and the temporary copy's folder are the whole list of places it wrote
        #expect(everythingUnder(engine).filter { $0.lowercased().contains("d3dmetal") || $0.lowercased().contains("gptk") }.isEmpty)
        #expect(!exists(engine.appending(path: "frameworks/renderer/d3dmetal")))
        #expect(!exists(engine.appending(path: "frameworks/renderer/apple_gptk")))
        #expect(try Data(contentsOf: engine.appending(path: "frameworks/renderer/dxmt/wine/x86_64-windows/d3d11.dll")) == Data("dxmt".utf8))
        #expect(try Data(contentsOf: engine.appending(path: "frameworks/renderer/dxvk/wine/d3d11.dll")) == Data("dxvk".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: engine.appending(path: "frameworks/libfoo.dylib").path) == "libfoo.1.dylib")
    }

    @Test("The engine's record keeps Highball's own url and checksum, and the licence flag follows the request")
    func recordIsOriginal() async throws {
        let work = try scratch()
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = try template(in: work)
        let paths = HighballPaths(home: work.appending(path: "Highball"))
        _ = try await EngineInstall.install(manifest: try manifest(archive: archive, in: work), acceptD3DMetal: false, paths: paths) { _ in }
        let saved = try EngineManifest.load(from: paths.engine("x64-test-r1").appending(path: "manifest.json"))
        #expect(saved.components["runtime"]?.url == archive)
        #expect(saved.components["runtime"]?.sha256 == (try sha(archive)))
        #expect((saved.acceptedLicenses ?? []).isEmpty)
    }

    @Test("A second install, which is what a repair runs, does not bring D3DMetal back")
    func secondInstall() async throws {
        let work = try scratch()
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = try template(in: work)
        let paths = HighballPaths(home: work.appending(path: "Highball"))
        let url = try manifest(archive: archive, in: work)
        for _ in 0..<2 {
            _ = try await EngineInstall.install(manifest: url, acceptD3DMetal: false, paths: paths) { _ in }
        }
        let engine = paths.engine("x64-test-r1")
        #expect(everythingUnder(engine).filter { $0.lowercased().contains("d3dmetal") }.isEmpty)
        #expect(exists(engine.appending(path: "frameworks/renderer/dxmt")))
    }

    @Test("A download that does not match Highball's checksum installs nothing")
    func tampered() async throws {
        let work = try scratch()
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = try template(in: work)
        let paths = HighballPaths(home: work.appending(path: "Highball"))
        let url = try manifest(archive: archive, sha256: String(repeating: "0", count: 64), in: work)
        await #expect(throws: (any Error).self) {
            _ = try await EngineInstall.install(manifest: url, acceptD3DMetal: false, paths: paths) { _ in }
        }
        #expect(!exists(paths.engine("x64-test-r1")))
    }

    @Test("A Template that hides D3DMetal under a name the patterns miss stops the install and leaves no copy")
    func failsClosed() async throws {
        let work = try scratch()
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = try template(in: work, hidden: true)
        let out = work.appending(path: "out")
        #expect(throws: (any Error).self) { try D3DMetalFilter.copy(archive, withoutD3DMetalInto: out) }
        #expect(!exists(out.appending(path: "runtime-filtered.tar")))
        let paths = HighballPaths(home: work.appending(path: "Highball"))
        await #expect(throws: (any Error).self) {
            _ = try await EngineInstall.install(manifest: try manifest(archive: archive, in: work), acceptD3DMetal: false, paths: paths) { _ in }
        }
        #expect(!exists(paths.engine("x64-test-r1")))
    }

    @Test("Only the component unpacked into frameworks is filtered")
    func appliesToTheTemplateOnly() throws {
        func component(into: String) throws -> EngineManifest.Component {
            let json: [String: Any] = ["kind": "runtime", "url": "file:///a.tar.xz", "sha256": "0",
                                       "extract": ["subpath": "x", "into": into]]
            return try JSONDecoder().decode(EngineManifest.Component.self, from: JSONSerialization.data(withJSONObject: json))
        }
        #expect(D3DMetalFilter.applies(to: try component(into: "frameworks")))
        #expect(!D3DMetalFilter.applies(to: try component(into: "frameworks/libMoltenVK.dylib")))
        #expect(!D3DMetalFilter.applies(to: try component(into: "renderers/dxmt/wine")))
    }

    // The bundled engines r26 and r28 pin D3DMetal as a component of its own, beside the Template's copy. Fails if one
    // is unpacked, or Highball's own shim or another part is dropped with it. [Claude Opus 5.6, 2026-12-23]
    @Test("Of all bundled engines, only r26 and r28 have a D3DMetal component, and only that one is left out")
    func bundledManifests() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/NotProtonApp/Resources/payload/highball-engines").standardizedFileURL
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        #expect(files.count >= 9)
        for file in files {
            let manifest = try EngineManifest.load(from: file)
            let left = manifest.components.filter { D3DMetalFilter.isD3DMetal($0.key, $0.value) }.map(\.key)
            let pinned = ["x64-crossover26.3-r26", "x64-crossover26.3-r28"].contains(manifest.id)
            #expect(left == (pinned ? ["d3dmetal"] : []), "\(manifest.id)")
            #expect(manifest.components["d3dmetal-tsshim"] != nil, "\(manifest.id)")
        }
    }

    // The component's file doesn't exist, so the install would fail if it were fetched. [Claude Opus 5.6, 2026-12-23]
    @Test("A D3DMetal component is neither fetched nor unpacked, and the engine's record still names it")
    func skipsTheComponent() async throws {
        let work = try scratch()
        defer { try? FileManager.default.removeItem(at: work) }
        let url = try manifest(archive: try template(in: work), in: work)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var components = try #require(json["components"] as? [String: Any])
        components["d3dmetal"] = [
            "kind": "renderer", "url": work.appending(path: "missing.tar.xz").absoluteString, "sha256": "0",
            "license": "apple-gptk-license-2023-08-17", "version": "D3DMetal-4.0b3 (test)", "order": 1,
            "extract": ["subpath": "renderers/d3dmetal", "into": "renderers/d3dmetal"],
        ]
        json["components"] = components
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let paths = HighballPaths(home: work.appending(path: "Highball"))
        _ = try await EngineInstall.install(manifest: url, acceptD3DMetal: false, paths: paths) { _ in }
        let engine = paths.engine("x64-test-r1")
        #expect(everythingUnder(engine).filter { $0.lowercased().contains("d3dmetal") }.isEmpty)
        #expect(exists(engine.appending(path: "frameworks/renderer/dxmt")))
        let saved = try EngineManifest.load(from: engine.appending(path: "manifest.json"))
        #expect(saved.components["d3dmetal"]?.version == "D3DMetal-4.0b3 (test)")
    }

    @Test("An engine without D3DMetal serves none until the user's own copy is in and the licence is accepted")
    func importedCopyOnSuchAnEngine() async throws {
        let work = try scratch()
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = try template(in: work)
        let paths = HighballPaths(home: work.appending(path: "Highball"))
        _ = try await EngineInstall.install(manifest: try manifest(archive: archive, in: work), acceptD3DMetal: false, paths: paths) { _ in }
        let engine = paths.engine("x64-test-r1")
        // Accepting without a copy offers nothing: there is nothing of Highball's own to switch on
        try EngineInstall.accept(engineID: "x64-test-r1", paths: paths)
        #expect(!(try EngineRenderers.available(engineID: "x64-test-r1", paths: paths)).contains("d3dmetal"))
        // The user's own copy, staged the way the app does (renderers/d3dmetal/wine), is then served
        try FileManager.default.createDirectory(at: engine.appending(path: "renderers/d3dmetal/wine"), withIntermediateDirectories: true)
        #expect(try EngineRenderers.available(engineID: "x64-test-r1", paths: paths).contains("d3dmetal"))
    }
}
