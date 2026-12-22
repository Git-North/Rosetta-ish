// Tests for the fork's D3DMetal import: finding Apple's files in a disk image, refusing what is not Apple's,
// copying them out intact, and cloning them into the engines. If these fail: an import could accept a wrong or
// tampered image, lose the framework's links, leave a variant with a symlink it cannot copy, or put a copy of
// the wrong version behind Highball's timestamp shim. The images here are built from fake files; no Apple
// file is involved, so the signature check is replaced by a switch. [Claude Sonnet 5.5, 2026-12-12]

import Foundation
import Testing

@testable import NotProtonApp

// One at a time. Why: the inspect test looks for any mounted import image, and saw those of the tests beside it.
// [Claude Opus 5.6, 2026-12-22]
@Suite("D3DMetal import", .serialized)
struct D3DMetalTests {

    // Lays out what a Game Porting Toolkit image holds: redist/lib/{external,wine/x86_64-windows} and a licence.
    private func makePayload(in root: URL, version: String = "9.9", marked: Bool = true) throws {
        let fm = FileManager.default
        let lib = root.appending(path: "redist/lib")
        let framework = lib.appending(path: "external/D3DMetal.framework")
        try fm.createDirectory(at: framework.appending(path: "Versions/A/Resources"), withIntermediateDirectories: true)
        try Data("framework binary".utf8).write(to: framework.appending(path: "Versions/A/D3DMetal"))
        let info: [String: Any] = ["CFBundleShortVersionString": version, "CFBundleIdentifier": "com.apple.D3DMetal"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: framework.appending(path: "Versions/A/Resources/Info.plist"))
        try fm.createSymbolicLink(atPath: framework.appending(path: "Versions/Current").path(percentEncoded: false), withDestinationPath: "A")
        try fm.createSymbolicLink(atPath: framework.appending(path: "D3DMetal").path(percentEncoded: false), withDestinationPath: "Versions/Current/D3DMetal")
        try Data("shared library".utf8).write(to: lib.appending(path: "external/libd3dshared.dylib"))
        let pe = lib.appending(path: "wine/x86_64-windows")
        try fm.createDirectory(at: pe, withIntermediateDirectories: true)
        for name in ["d3d11.dll", "d3d12.dll", "dxgi.dll", "nvapi64.dll"] {
            var dll = Data(count: 0x100)
            dll[0] = 0x4D; dll[1] = 0x5A; dll[0x3C] = 0x80
            if marked { dll.replaceSubrange(0x40..<0x50, with: Data("Wine builtin DLL".utf8)) }
            try dll.write(to: pe.appending(path: name))
        }
        try Data("{\\rtf1 Apple test licence text}".utf8).write(to: root.appending(path: "License.rtf"))
    }

    private func makeImage(from folder: URL, to image: URL) throws {
        // Through DiskImage, like the importer. Why: hdiutil create failed now and then on the macOS 27 runners,
        // failing these tests for no fault of the importer. [Claude Opus 5.5, 2026-12-13]
        let result = try DiskImage.create(from: folder, to: image)
        #expect(result.status == 0, "\(result.stderr)")
    }

    private let apple: D3DMetalImporter.Verifier = { _, _ in true }
    private let notApple: D3DMetalImporter.Verifier = { _, _ in false }

    // Fails if the licence is not read from the image, or the version, hash and name are wrong.
    @Test("An image is inspected: version, licence text and hash, and it is detached again")
    func inspect() throws {
        let scratch = try scratchDirectory("d3dm-inspect")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let content = scratch.appending(path: "content")
        try makePayload(in: content)
        let image = scratch.appending(path: "gptk.dmg")
        try makeImage(from: content, to: image)
        let inspection = try D3DMetalImporter.inspect(image: image, verify: apple)
        #expect(inspection.version == "9.9")
        #expect(inspection.licence.contains("Apple test licence text"))
        #expect(inspection.imageName == "gptk.dmg")
        #expect(inspection.imageSHA256 == (try Digest.sha256(of: image)))
        // mount(8) lists the importer's mount point while it is mounted, on every macOS. [Claude Opus 5.5, 2026-12-13]
        let mounted = try Shell.run("/sbin/mount", []).stdout
        #expect(!mounted.contains("d3dmetal-mount-"))
    }

    // Fails if a file that is not signed by Apple, or a DLL that is not a Wine builtin, gets imported.
    @Test("Files that are not Apple's are refused")
    func refusals() throws {
        let scratch = try scratchDirectory("d3dm-refuse")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let content = scratch.appending(path: "content")
        try makePayload(in: content)
        let image = scratch.appending(path: "gptk.dmg")
        try makeImage(from: content, to: image)
        #expect(throws: StepFailure.self) { try D3DMetalImporter.inspect(image: image, verify: notApple) }
        let unmarked = scratch.appending(path: "unmarked")
        try makePayload(in: unmarked, marked: false)
        let other = scratch.appending(path: "other.dmg")
        try makeImage(from: unmarked, to: other)
        #expect(throws: StepFailure.self) { try D3DMetalImporter.inspect(image: other, verify: apple) }
        let empty = scratch.appending(path: "empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: empty.appending(path: "readme.txt"))
        let none = scratch.appending(path: "none.dmg")
        try makeImage(from: empty, to: none)
        #expect(throws: StepFailure.self) { try D3DMetalImporter.inspect(image: none, verify: apple) }
    }

    // Fails if an image inside the image is not looked into.
    @Test("A disk image inside the disk image is found")
    func nested() throws {
        let scratch = try scratchDirectory("d3dm-nested")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let content = scratch.appending(path: "content")
        try makePayload(in: content)
        let inner = scratch.appending(path: "outer/inner.dmg")
        try FileManager.default.createDirectory(at: inner.deletingLastPathComponent(), withIntermediateDirectories: true)
        try makeImage(from: content, to: inner)
        let outer = scratch.appending(path: "outer.dmg")
        try makeImage(from: scratch.appending(path: "outer"), to: outer)
        #expect(try D3DMetalImporter.inspect(image: outer, verify: apple).version == "9.9")
    }

    // Fails if the copy loses the framework's links, the record, or leaves a half copy behind.
    @Test("The import copies the files with their links and writes source.json")
    func importCopy() throws {
        let scratch = try scratchDirectory("d3dm-import")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let content = scratch.appending(path: "content")
        try makePayload(in: content)
        let image = scratch.appending(path: "gptk.dmg")
        try makeImage(from: content, to: image)
        let store = scratch.appending(path: "addons/d3dmetal")
        let source = try D3DMetalImporter.importImage(image, store: store, verify: apple)
        #expect(source.version == "9.9" && source.dmg == "gptk.dmg")
        #expect(D3DMetalStore.isComplete(store))
        #expect(D3DMetalStore.source(in: store)?.dmgSHA256 == source.dmgSHA256)
        let link = try FileManager.default.destinationOfSymbolicLink(
            atPath: store.appending(path: "external/D3DMetal.framework/D3DMetal").path(percentEncoded: false))
        #expect(link == "Versions/Current/D3DMetal")
        #expect(D3DMetalStore.dllNames(in: store) == ["d3d11.dll", "d3d12.dll", "dxgi.dll", "nvapi64.dll"])
        #expect(!FileManager.default.fileExists(atPath: scratch.appending(path: "addons/.d3dmetal.new").path(percentEncoded: false)))
        // A refused import leaves the earlier copy alone
        #expect(throws: StepFailure.self) { try D3DMetalImporter.importImage(image, store: store, verify: notApple) }
        #expect(D3DMetalStore.isComplete(store))
    }

    // Fails if Whisky's copy has links where a variant needs files, or loses its own framework links.
    @Test("A Whisky runner gets regular-file clones for the variant and a framework with its links")
    func stageWhisky() throws {
        let scratch = try scratchDirectory("d3dm-whisky")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let content = scratch.appending(path: "content")
        try makePayload(in: content)
        let image = scratch.appending(path: "gptk.dmg")
        try makeImage(from: content, to: image)
        let store = scratch.appending(path: "store")
        try D3DMetalImporter.importImage(image, store: store, verify: apple)
        let root = scratch.appending(path: "runners/whisky-1/root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(try D3DMetalStore.stageWhisky(runnerRoot: root, store: store))
        let staged = root.appending(path: "renderers/d3dmetal")
        func type(_ path: String) -> FileAttributeType? {
            (try? FileManager.default.attributesOfItem(atPath: staged.appending(path: path).path(percentEncoded: false)))?[.type] as? FileAttributeType
        }
        for name in ["d3d11", "d3d12", "dxgi", "nvapi64"] {
            #expect(type("wine/x86_64-windows/\(name).dll") == .typeRegular)
            #expect(type("wine/x86_64-unix/\(name).so") == .typeRegular, "\(name).so must be a file a variant can copy")
        }
        #expect(try Data(contentsOf: staged.appending(path: "wine/x86_64-unix/d3d11.so")) == Data("shared library".utf8))
        #expect(type("external/D3DMetal.framework/D3DMetal") == .typeSymbolicLink)
        #expect(type("external/libd3dshared.dylib") == .typeRegular)
        #expect(type("wine/x86_64-windows/nvngx.dll") == nil, "no aliases without Apple's bridge")
        // With GPTK's nvngx-on-metalfx.dll, the names NGX and Streamline load come along, each with a .so half.
        // Fails if Whisky loses DLSS's bridge names. [Claude Opus 5.5, 2026-12-13]
        try Data("bridge".utf8).write(to: D3DMetalStore.windowsFolder(in: store).appending(path: "nvngx-on-metalfx.dll"))
        #expect(try D3DMetalStore.stageWhisky(runnerRoot: root, store: store))
        for name in ["nvngx", "_nvngx", "nvngx-on-metalfx"] {
            #expect(type("wine/x86_64-windows/\(name).dll") == .typeRegular, "\(name).dll")
            #expect(type("wine/x86_64-unix/\(name).so") == .typeRegular, "\(name).so")
        }
        #expect(try Data(contentsOf: staged.appending(path: "wine/x86_64-windows/_nvngx.dll")) == Data("bridge".utf8))
        // Nothing to lay out without an import, or without a runner
        #expect(try !D3DMetalStore.stageWhisky(runnerRoot: root, store: scratch.appending(path: "nothing")))
        #expect(try !D3DMetalStore.stageWhisky(runnerRoot: scratch.appending(path: "no-runner"), store: store))
    }

    // Fails if a copy of another major version goes in front of Highball's shim, or the engine's own copy is touched.
    @Test("Highball takes the imported copy only at the same major version, and keeps its own copy")
    func stageHighball() throws {
        let scratch = try scratchDirectory("d3dm-highball")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let content = scratch.appending(path: "content")
        try makePayload(in: content, version: "3.1")
        let image = scratch.appending(path: "gptk.dmg")
        try makeImage(from: content, to: image)
        let store = scratch.appending(path: "store")
        try D3DMetalImporter.importImage(image, store: store, verify: apple)

        func engine(_ name: String, version: String) throws -> URL {
            let directory = scratch.appending(path: name)
            let own = directory.appending(path: "frameworks/renderer/d3dmetal/external/D3DMetal.framework/Versions/A/Resources")
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0)
                .write(to: own.appending(path: "Info.plist"))
            return directory
        }
        let same = try engine("same", version: "3.0")
        #expect(try D3DMetalStore.stageHighball(engineDirectory: same, store: store) == nil)
        #expect(FileManager.default.fileExists(atPath: same.appending(path: "renderers/d3dmetal/wine/x86_64-windows/d3d11.dll").path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: same.appending(path: "frameworks/renderer/d3dmetal/external").path(percentEncoded: false)))
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: same.appending(path: "renderers/d3dmetal/wine/x86_64-unix/d3d11.so").path(percentEncoded: false))
        #expect(link == "../../external/libd3dshared.dylib")

        let newer = try engine("newer", version: "4.0b2")
        let why = try D3DMetalStore.stageHighball(engineDirectory: newer, store: store)
        #expect(why != nil)
        #expect(!FileManager.default.fileExists(atPath: newer.appending(path: "renderers/d3dmetal").path(percentEncoded: false)))
    }

    // Imports one fake image of `version` into `store`. [Claude Opus 5.5, 2026-12-12]
    private func importFake(_ version: String, into store: URL, scratch: URL) throws {
        let content = scratch.appending(path: "content-\(version)")
        try makePayload(in: content, version: version)
        let image = scratch.appending(path: "gptk-\(version).dmg")
        try makeImage(from: content, to: image)
        try D3DMetalImporter.importImage(image, store: store, verify: apple)
    }

    // Fails if an import is not kept under its version, the menu lists versions out of order, or picking an
    // older version leaves the copy in use half made. [Claude Opus 5.5, 2026-12-12]
    @Test("Each imported version is kept, and any kept one can be made the copy in use")
    func keptVersions() throws {
        let scratch = try scratchDirectory("d3dm-versions")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = scratch.appending(path: "addons/d3dmetal")
        let library = scratch.appending(path: "addons/d3dmetal-versions")
        try importFake("3.0", into: store, scratch: scratch)
        try D3DMetalStore.keepInLibrary(store: store, library: library)
        try importFake("4.0b2", into: store, scratch: scratch)
        try D3DMetalStore.keepInLibrary(store: store, library: library)
        #expect(D3DMetalStore.versions(in: library).map(\.version) == ["3.0", "4.0b2"])
        #expect(D3DMetalStore.source(in: store)?.version == "4.0b2")

        try D3DMetalStore.use(version: "3.0", store: store, library: library)
        #expect(D3DMetalStore.isComplete(store))
        #expect(D3DMetalStore.source(in: store)?.version == "3.0")
        // Keeping the copy in use again changes nothing, and a version never imported is refused
        try D3DMetalStore.keepInLibrary(store: store, library: library)
        #expect(D3DMetalStore.versions(in: library).count == 2)
        #expect(throws: StepFailure.self) { try D3DMetalStore.use(version: "9.9", store: store, library: library) }
        #expect(D3DMetalStore.source(in: store)?.version == "3.0")
    }

    // Fails if switching to a version of another major leaves the earlier staged copy in front of Highball's
    // shim, or if a renderers folder Rosetta-ish did not make is removed. [Claude Opus 5.5, 2026-12-12]
    @Test("Switching to another major version takes Highball back to its own copy")
    func highballSwitchBack() throws {
        let scratch = try scratchDirectory("d3dm-switch")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = scratch.appending(path: "store")
        try importFake("3.1", into: store, scratch: scratch)
        let engine = scratch.appending(path: "engine")
        let own = engine.appending(path: "frameworks/renderer/d3dmetal/external/D3DMetal.framework/Versions/A/Resources")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": "3.0"], format: .xml, options: 0)
            .write(to: own.appending(path: "Info.plist"))
        let staged = engine.appending(path: "renderers/d3dmetal")
        #expect(try D3DMetalStore.stageHighball(engineDirectory: engine, store: store) == nil)
        #expect(FileManager.default.fileExists(atPath: staged.path(percentEncoded: false)))

        try importFake("4.0", into: store, scratch: scratch)
        #expect(try D3DMetalStore.stageHighball(engineDirectory: engine, store: store) != nil)
        #expect(!FileManager.default.fileExists(atPath: staged.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: engine.appending(path: "frameworks/renderer/d3dmetal/external").path(percentEncoded: false)))

        // A renderers folder without Rosetta-ish's source.json is someone else's and stays
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        _ = try D3DMetalStore.stageHighball(engineDirectory: engine, store: store)
        #expect(FileManager.default.fileExists(atPath: staged.path(percentEncoded: false)))
    }

    @Test("The leading number of a version is its major, 4 for 4.0b2")
    func major() {
        #expect(D3DMetalStore.major(of: "4.0b2") == 4)
        #expect(D3DMetalStore.major(of: "3.0") == 3)
        #expect(D3DMetalStore.major(of: "beta") == nil)
    }
}
