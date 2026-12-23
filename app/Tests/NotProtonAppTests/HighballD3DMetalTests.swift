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
    private func makeStore(version: String, in scratch: URL) throws -> URL {
        let fm = FileManager.default
        let store = scratch.appending(path: "store")
        let framework = store.appending(path: "external/D3DMetal.framework/Versions/A/Resources")
        try fm.createDirectory(at: framework, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0)
            .write(to: framework.appending(path: "Info.plist"))
        try Data("shared".utf8).write(to: store.appending(path: "external/libd3dshared.dylib"))
        try fm.createDirectory(at: store.appending(path: "wine/x86_64-windows"), withIntermediateDirectories: true)
        for dll in ["d3d11.dll", "d3d12.dll", "dxgi.dll"] { try Data(dll.utf8).write(to: store.appending(path: "wine/x86_64-windows/\(dll)")) }
        let source = D3DMetalStore.Source(dmg: "fake.dmg", dmgSHA256: "abc", version: version, importedAt: Date())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(source).write(to: store.appending(path: "source.json"))
        #expect(D3DMetalStore.isComplete(store))
        return store
    }

    /// An engine as the new download leaves it: no frameworks/renderer/d3dmetal at all.
    private func makeEngine(accepted: Bool, in scratch: URL) throws -> HighballEngine {
        let directory = scratch.appending(path: "engines/e1")
        try FileManager.default.createDirectory(at: directory.appending(path: "frameworks/renderer/dxmt"), withIntermediateDirectories: true)
        return HighballEngine(id: "e1", directory: directory, displayName: "E1", support: .unsupported, d3dmetalAccepted: accepted)
    }

    private func staged(_ engine: HighballEngine) -> Bool {
        FileManager.default.fileExists(atPath: engine.directory.appending(path: "renderers/d3dmetal/wine/x86_64-windows/d3d11.dll").path)
    }

    @Test("An engine with no D3DMetal of its own takes an import of the shim's major version, and accepts once")
    func takesTheImport() throws {
        let scratch = try scratchDirectory("hb-d3dm-take")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = try makeStore(version: "3.1", in: scratch)
        let engine = try makeEngine(accepted: false, in: scratch)
        var accepted: [String] = []
        let why = try HighballD3DMetal.share(engine, store: store) { accepted.append($0.id) }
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

    // Fails if the licence is recorded on another engine, or Steam's renderer list isn't renewed, so D3DMetal would
    // not show up after an import. [Claude Opus 5.6, 2026-12-23]
    @Test("Accepting names the engine to the helper and renews the renderer list, whose failure stops nothing")
    func acceptsWithHelper() throws {
        let scratch = try scratchDirectory("hb-d3dm-accept")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let engine = try makeEngine(accepted: false, in: scratch)
        var renewed = 0
        try HighballD3DMetal.acceptWithHelper(engine, helper: makeHelper(status: 0, in: scratch)) {
            renewed += 1
            throw StepFailure(step: "list", detail: "not written")
        }
        #expect(try String(contentsOf: scratch.appending(path: "arguments"), encoding: .utf8) == "accept --engine e1\n")
        #expect(renewed == 1)
    }

    // Fails if a licence that was not recorded passes as recorded. [Claude Opus 5.6, 2026-12-23]
    @Test("A helper that fails is reported in its own words, and the list is left alone")
    func acceptFails() throws {
        let scratch = try scratchDirectory("hb-d3dm-refused")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let engine = try makeEngine(accepted: false, in: scratch)
        var renewed = 0
        let failure = #expect(throws: StepFailure.self) {
            try HighballD3DMetal.acceptWithHelper(engine, helper: makeHelper(status: 1, in: scratch)) { renewed += 1 }
        }
        #expect(failure?.detail == "no such engine")
        #expect(renewed == 0)
    }

    @Test("An engine that already accepted is not asked to accept again")
    func alreadyAccepted() throws {
        let scratch = try scratchDirectory("hb-d3dm-already")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = try makeStore(version: "3.0", in: scratch)
        let engine = try makeEngine(accepted: true, in: scratch)
        var calls = 0
        #expect(try HighballD3DMetal.share(engine, store: store) { _ in calls += 1 } == nil)
        #expect(staged(engine) && calls == 0)
    }

    @Test("A copy of another major version goes in nowhere and accepts nothing, and says what the shim needs")
    func wrongMajor() throws {
        let scratch = try scratchDirectory("hb-d3dm-major")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = try makeStore(version: "4.0b2", in: scratch)
        let engine = try makeEngine(accepted: false, in: scratch)
        var calls = 0
        let why = try HighballD3DMetal.share(engine, store: store) { _ in calls += 1 }
        #expect(why?.contains("4.0b2") == true)
        #expect(!staged(engine) && calls == 0)
    }

    @Test("Without an import nothing is staged and nothing is accepted")
    func noImport() throws {
        let scratch = try scratchDirectory("hb-d3dm-none")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let engine = try makeEngine(accepted: false, in: scratch)
        var calls = 0
        let why = try HighballD3DMetal.share(engine, store: scratch.appending(path: "empty")) { _ in calls += 1 }
        #expect(why != nil)
        #expect(!staged(engine) && calls == 0)
    }

    @Test("An engine from before the change, with its own copy and acceptance, still takes a matching import")
    func olderEngine() throws {
        let scratch = try scratchDirectory("hb-d3dm-old")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = try makeStore(version: "3.1", in: scratch)
        let engine = try makeEngine(accepted: true, in: scratch)
        let own = engine.directory.appending(path: "frameworks/renderer/d3dmetal/external/D3DMetal.framework/Versions/A/Resources")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": "3.0"], format: .xml, options: 0)
            .write(to: own.appending(path: "Info.plist"))
        var calls = 0
        #expect(try HighballD3DMetal.share(engine, store: store) { _ in calls += 1 } == nil)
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
