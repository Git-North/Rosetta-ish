// Tests for how the user's own D3DMetal reaches a Highball engine that came without one. If these fail, an
// engine installed without D3DMetal cannot take the import, takes one of the wrong major version behind the
// timestamp shim, accepts Apple's licence when no copy went in (which would switch on a copy that is not the
// user's), or the download and menu offer a licence again. The store is built from fake files; no Apple file is
// involved and no helper runs. [Claude Sonnet 5.5, 2026-12-23]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Highball takes only the imported D3DMetal", .serialized)
struct HighballD3DMetalTests {

    /// A whole import as the store holds it: record, Apple's two libraries and the three DLLs.
    private func makeStore(version: String, in scratch: URL, at folder: String = "store") throws -> URL {
        let fm = FileManager.default
        let store = scratch.appending(path: folder)
        let framework = store.appending(path: "external/D3DMetal.framework/Versions/A/Resources")
        try fm.createDirectory(at: framework, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0)
            .write(to: framework.appending(path: "Info.plist"))
        try Data("shared".utf8).write(to: store.appending(path: "external/libd3dshared.dylib"))
        try fm.createDirectory(at: store.appending(path: "wine/x86_64-windows"), withIntermediateDirectories: true)
        for dll in ["d3d11.dll", "d3d12.dll", "dxgi.dll"] { try Data(dll.utf8).write(to: store.appending(path: "wine/x86_64-windows/\(dll)")) }
        let source = D3DMetalStore.Source(dmg: "fake.dmg", dmgSHA256: "sha-\(version)", version: version, importedAt: Date())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(source).write(to: store.appending(path: "source.json"))
        #expect(D3DMetalStore.isComplete(store))
        return store
    }

    /// An engine as the new download leaves it: no frameworks/renderer/d3dmetal at all. `manifest` names a bundled
    /// engine whose record it gets. [Claude Opus 5.6, 2026-12-23]
    private func makeEngine(accepted: Bool, in scratch: URL, id: String = "e1", manifest: String? = nil) throws -> HighballEngine {
        let directory = scratch.appending(path: "engines/\(id)")
        try FileManager.default.createDirectory(at: directory.appending(path: "frameworks/renderer/dxmt"), withIntermediateDirectories: true)
        if let manifest {
            let bundled = URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "../../Sources/NotProtonApp/Resources/payload/highball-engines/\(manifest).json").standardizedFileURL
            try FileManager.default.copyItem(at: bundled, to: directory.appending(path: "manifest.json"))
        }
        return HighballEngine(id: id, directory: directory, displayName: id.uppercased(),
                              support: .supported(try #require(HighballInstaller.build)), d3dmetalAccepted: accepted)
    }

    private func staged(_ engine: HighballEngine) -> Bool {
        FileManager.default.fileExists(atPath: engine.directory.appending(path: "renderers/d3dmetal/wine/x86_64-windows/d3d11.dll").path)
    }

    @Test("An engine with no D3DMetal of its own takes an import of the shim's major version, and accepts once")
    func takesTheImport() throws {
        let scratch = try scratchDirectory("hb-d3dm-take")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = try makeStore(version: "3.1", in: scratch, at: "library/3.1")
        let engine = try makeEngine(accepted: false, in: scratch)
        var accepted: [String] = []
        let why = try HighballD3DMetal.share(engine, library: scratch.appending(path: "library")) { accepted.append($0.id) }
        #expect(why == nil)
        #expect(staged(engine))
        #expect(accepted == ["e1"])
        // The record of where it came from travels with the copy, so a later import can tell it is ours
        #expect(D3DMetalStore.source(in: engine.directory.appending(path: "renderers/d3dmetal"))?.version == "3.1")
    }

    /// A stand-in for highball-env: writes down its arguments, prints a line to each output and ends with `status`.
    private func makeHelper(status: Int, in scratch: URL) throws -> URL {
        let helper = scratch.appending(path: "highball-env")
        let script = "#!/bin/sh\necho \"$*\" > \"$(dirname \"$0\")/arguments\"\necho 'no such engine' >&2\nexit \(status)\n"
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        return helper
    }

    // Fails if the licence is recorded on another engine, or one that was not recorded passes as recorded. [Claude Opus 5.6, 2026-12-23]
    @Test("Accepting names the engine to the helper, and a helper that fails is reported in its own words")
    func acceptsWithHelper() throws {
        let scratch = try scratchDirectory("hb-d3dm-accept")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let engine = try makeEngine(accepted: false, in: scratch)
        try HighballD3DMetal.acceptWithHelper(engine, helper: makeHelper(status: 0, in: scratch))
        #expect(try String(contentsOf: scratch.appending(path: "arguments"), encoding: .utf8) == "accept --engine e1\n")
        let failure = #expect(throws: StepFailure.self) {
            try HighballD3DMetal.acceptWithHelper(engine, helper: makeHelper(status: 1, in: scratch))
        }
        #expect(failure?.detail == "no such engine")
    }

    // Fails if the options panel misses D3DMetal again: on an engine that carried the licence over from another one,
    // or because the list is written before the copy is in. [Claude Opus 5.6, 2026-12-23]
    @Test("The renderer list is written once after sharing, with the copies in, also when no licence had to be recorded")
    func listAfterSharing() throws {
        let scratch = try scratchDirectory("hb-d3dm-list")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = try makeStore(version: "3.0", in: scratch)
        let carried = try makeEngine(accepted: true, in: scratch)
        let fresh = try makeEngine(accepted: false, in: scratch, id: "e2")
        var steps: [String] = []
        let notes = HighballD3DMetal.shareAll([carried, fresh], store: store, library: scratch.appending(path: "library"),
                                              accept: { steps.append("accept \($0.id)") }) {
            steps.append("list \(staged(carried)) \(staged(fresh))")
            throw StepFailure(step: "list", detail: "not written")
        }
        #expect(steps == ["accept e2", "list true true"])
        #expect(notes.count == 2 && notes.allSatisfy { $0.contains("3.0") })
        // No engine, nothing to list
        #expect(HighballD3DMetal.shareAll([], store: store, accept: { _ in }) { steps.append("list") }.isEmpty)
        #expect(steps.count == 2)
    }

    // The callers: a later engine goes through shareWithHighball, an import and a version switch through
    // shareEverywhere. Fails if one of them stops ending in shareAll, which writes the list. [Claude Opus 5.6, 2026-12-23]
    @Test("An engine set up later, an import and a switch all go through the one path that writes the list")
    func callers() throws {
        let scratch = try scratchDirectory("hb-d3dm-callers")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = try makeStore(version: "3.0", in: scratch)
        let engine = try makeEngine(accepted: true, in: scratch)
        var shared: [[String]] = []
        let share = { (engines: [HighballEngine]) -> [String] in shared.append(engines.map(\.id)); return ["done"] }
        #expect(D3DMetalStore.shareWithHighball(engines: [engine], store: store, share: share) == " done")
        #expect(D3DMetalStore.shareWithHighball(engines: [engine], store: scratch.appending(path: "empty"), share: share).isEmpty)
        #expect(D3DMetalStore.shareEverywhere(runners: scratch.appending(path: "runners"), engines: [engine], share: share) == ["done"])
        #expect(shared == [["e1"], ["e1"]])
    }

    private func version(_ engine: HighballEngine) -> String? { D3DMetalStore.versionUsed(byEngine: engine.directory) }

    // Fails if the version picked for Whisky changes what Highball gets: 4.x there took 3.x away here. [Claude Opus 5.6, 2026-12-23]
    @Test("Whisky uses the picked version, a Highball engine the newest import made for it, whatever is picked")
    func separateChoices() throws {
        let scratch = try scratchDirectory("hb-d3dm-separate")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let library = scratch.appending(path: "library"), store = scratch.appending(path: "store")
        let runner = scratch.appending(path: "whisky")
        try FileManager.default.createDirectory(at: runner, withIntermediateDirectories: true)
        let engine = try makeEngine(accepted: true, in: scratch)
        for imported in ["3.0", "4.0"] { _ = try makeStore(version: imported, in: scratch, at: "library/\(imported)") }
        func pick(_ wanted: String) throws {
            try D3DMetalStore.use(version: wanted, store: store, library: library)
            try D3DMetalStore.stageWhisky(runnerRoot: runner, store: store)
            _ = HighballD3DMetal.shareAll([engine], store: store, library: library, accept: { _ in }) { }
        }
        func whisky() -> String? { D3DMetalStore.source(in: runner.appending(path: "renderers/d3dmetal"))?.version }
        try pick("3.0")
        #expect(whisky() == "3.0" && version(engine) == "3.0")
        try pick("4.0")
        #expect(whisky() == "4.0" && version(engine) == "3.0")
        #expect(D3DMetalStore.usage(engines: [engine], store: store) == ["Whisky Wine: D3DMetal 4.0", "E1: D3DMetal 3.0"])
        // A newer 3.x replaces the older one in Highball, also while Whisky stays on 4.x
        _ = try makeStore(version: "3.1", in: scratch, at: "library/3.1")
        try pick("4.0")
        #expect(whisky() == "4.0" && version(engine) == "3.1")
        // The older one can still be picked for Whisky
        try pick("3.0")
        #expect(whisky() == "3.0" && version(engine) == "3.1")
    }

    // An app version without the library kept an import only in `store`. Fails if such an import gets lost when another
    // version is picked, or never reaches Highball. [Claude Opus 5.6, 2026-12-23]
    @Test("An import from before the library is kept, both when it is shared and when another version is picked")
    func olderImport() throws {
        let scratch = try scratchDirectory("hb-d3dm-before")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let library = scratch.appending(path: "library")
        let store = try makeStore(version: "3.0", in: scratch)
        let engine = try makeEngine(accepted: true, in: scratch)
        _ = HighballD3DMetal.shareAll([engine], store: store, library: library, accept: { _ in }) { }
        #expect(D3DMetalStore.versions(in: library).map(\.version) == ["3.0"] && version(engine) == "3.0")

        try FileManager.default.removeItem(at: library)
        _ = try makeStore(version: "4.0", in: scratch, at: "library/4.0")
        try D3DMetalStore.use(version: "4.0", store: store, library: library)
        #expect(D3DMetalStore.versions(in: library).map(\.version) == ["3.0", "4.0"])
        #expect(D3DMetalStore.source(in: store)?.version == "4.0")
    }

    // A fitting copy an older app version put into an engine can be the only one left. [Claude Opus 5.6, 2026-12-23]
    @Test("A fitting copy that is no longer kept in the library stays in the engine")
    func onlyCopyLeft() throws {
        let scratch = try scratchDirectory("hb-d3dm-last")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let engine = try makeEngine(accepted: true, in: scratch)
        _ = try makeStore(version: "3.0", in: scratch, at: "engines/e1/renderers/d3dmetal")
        _ = try makeStore(version: "4.0", in: scratch, at: "library/4.0")
        #expect(try D3DMetalStore.stageHighball(engineDirectory: engine.directory, library: scratch.appending(path: "library")) == nil)
        #expect(version(engine) == "3.0")
    }

    @Test("A beta is older than its release, and numbers count as numbers", arguments: [
        ("3.0", "3.1", true), ("4.0b3", "4.0", true), ("4.0", "4.0b3", false), ("4.0b2", "4.0b10", true), ("3.9", "3.10", true), ("3.0", "3.0", false),
    ])
    func order(a: String, b: String, older: Bool) {
        #expect(D3DMetalStore.isOlder(a, b) == older)
    }

    // Fails if a switch that leaves Highball without D3DMetal says nothing, or the panel still offers it after. [Claude Opus 5.6, 2026-12-23]
    @Test("With no fitting version kept, a copy that no longer fits goes, the note says what to import, the list is renewed")
    func saysWhatIsMissing() throws {
        let scratch = try scratchDirectory("hb-d3dm-missing")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = try makeStore(version: "4.0", in: scratch)
        let engine = try makeEngine(accepted: true, in: scratch)
        _ = try makeStore(version: "2.1", in: scratch, at: "engines/e1/renderers/d3dmetal")
        #expect(staged(engine))
        var lists = 0
        let notes = HighballD3DMetal.shareAll([engine], store: store, library: scratch.appending(path: "library"), accept: { _ in }) { lists += 1 }
        #expect(!staged(engine) && lists == 1)
        #expect(notes.count == 1 && notes[0].contains("3.x") && notes[0].contains("4.0"))
        #expect(D3DMetalStore.usage(engines: [engine], store: store) == ["Whisky Wine: D3DMetal 4.0", "E1: none, import a 3.x release"])
    }

    // r26 and r28 pin D3DMetal 4 and a shim made for it. Fails if a 3.x copy goes behind that shim. [Claude Opus 5.6, 2026-12-23]
    @Test("The engine's manifest decides the version: r28 takes 4.x and refuses 3.x, r29 the other way round",
          arguments: [("x64-crossover26.3-r28", 4), ("x64-crossover26.3-r26", 4), ("x64-crossover26.3-r29", 3)])
    func manifestDecides(manifest: String, major: Int) throws {
        let scratch = try scratchDirectory("hb-d3dm-manifest")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let engine = try makeEngine(accepted: true, in: scratch, manifest: manifest)
        #expect(D3DMetalStore.highballMajor(engineDirectory: engine.directory) == major)
        #expect(D3DMetalReleases.highballMajors(engines: [engine]) == [major])
        for imported in ["3.0", "4.0b3"] { _ = try makeStore(version: imported, in: scratch, at: "library/\(imported)") }
        #expect(try D3DMetalStore.stageHighball(engineDirectory: engine.directory, library: scratch.appending(path: "library")) == nil)
        #expect(version(engine).flatMap(D3DMetalStore.major(of:)) == major)
    }

    // Highball's own r26 and r28 bring their copy in the same folder, with no second one behind it. [Claude Opus 5.6, 2026-12-23]
    @Test("A copy Highball put into the engine itself is never replaced")
    func leavesHighballsOwn() throws {
        let scratch = try scratchDirectory("hb-d3dm-theirs")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = try makeStore(version: "3.0", in: scratch, at: "library/3.0")
        let engine = try makeEngine(accepted: false, in: scratch)
        let theirs = engine.directory.appending(path: "renderers/d3dmetal/wine/theirs.dll")
        try FileManager.default.createDirectory(at: theirs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: theirs)
        var calls = 0
        let why = try HighballD3DMetal.share(engine, library: scratch.appending(path: "library")) { _ in calls += 1 }
        #expect(why != nil && calls == 0)
        #expect(try Data(contentsOf: theirs) == Data("theirs".utf8))
    }

    @Test("An engine that already accepted is not asked to accept again")
    func alreadyAccepted() throws {
        let scratch = try scratchDirectory("hb-d3dm-already")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = try makeStore(version: "3.0", in: scratch, at: "library/3.0")
        let engine = try makeEngine(accepted: true, in: scratch)
        var calls = 0
        #expect(try HighballD3DMetal.share(engine, library: scratch.appending(path: "library")) { _ in calls += 1 } == nil)
        #expect(staged(engine) && calls == 0)
    }

    @Test("A copy of another major version goes in nowhere and accepts nothing, and says what the shim needs")
    func wrongMajor() throws {
        let scratch = try scratchDirectory("hb-d3dm-major")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = try makeStore(version: "4.0b2", in: scratch, at: "library/4.0b2")
        let engine = try makeEngine(accepted: false, in: scratch)
        var calls = 0
        let why = try HighballD3DMetal.share(engine, library: scratch.appending(path: "library")) { _ in calls += 1 }
        #expect(why?.contains("4.0b2") == true)
        #expect(!staged(engine) && calls == 0)
    }

    @Test("Without an import nothing is staged and nothing is accepted")
    func noImport() throws {
        let scratch = try scratchDirectory("hb-d3dm-none")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let engine = try makeEngine(accepted: false, in: scratch)
        var calls = 0
        let why = try HighballD3DMetal.share(engine, library: scratch.appending(path: "library")) { _ in calls += 1 }
        #expect(why != nil)
        #expect(!staged(engine) && calls == 0)
    }

    @Test("An engine from before the change, with its own copy and acceptance, still takes a matching import")
    func olderEngine() throws {
        let scratch = try scratchDirectory("hb-d3dm-old")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = try makeStore(version: "3.1", in: scratch, at: "library/3.1")
        let engine = try makeEngine(accepted: true, in: scratch)
        let own = engine.directory.appending(path: "frameworks/renderer/d3dmetal/external/D3DMetal.framework/Versions/A/Resources")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": "3.0"], format: .xml, options: 0)
            .write(to: own.appending(path: "Info.plist"))
        var calls = 0
        #expect(try HighballD3DMetal.share(engine, library: scratch.appending(path: "library")) { _ in calls += 1 } == nil)
        #expect(staged(engine) && calls == 0)
        #expect(FileManager.default.fileExists(atPath: own.path))
    }

    // Reads the view's source: the call that starts the download sits in a SwiftUI closure no test can press.
    @Test("The download sheet never passes the licence on, and the Enable item is hidden")
    func downloadAndMenu() throws {
        #expect(!HighballD3DMetal.offersEnable)
        let view = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/NotProtonApp/Views/StatusView.swift").standardizedFileURL
        let source = try String(contentsOf: view, encoding: .utf8)
        #expect(source.contains("downloadHighballEngine(acceptD3DMetal: false)"))
        #expect(!source.contains("acceptD3DMetal: choice"))
        #expect(!source.contains("acceptD3DMetal: true"))
    }
}
