// Downloads a Highball engine and records Apple's D3DMetal licence, with Highball's own EngineStore,
// into Highball's standard folder so the Highball app and Proton-ish share the engine.
// fork: the engine is installed without Apple's D3DMetal, see D3DMetalFilter.swift [Claude Sonnet 5.5, 2026-12-23]

import Foundation
import HighballKit

public enum EngineInstall {

    public static var d3dmetalLicence: String { EngineManifest.gatedRenderers["d3dmetal"] ?? "apple-gptk-license-2023-08-17" }

    /// The licence is passed only when the user accepted it; an acceptance the user already gave on
    /// another installed engine carries over, as in Highball.
    public static func install(manifest url: URL, acceptD3DMetal: Bool, paths: HighballPaths = HighballPaths(),
                               report: @escaping @Sendable (String) -> Void) async throws -> String {
        let manifest = try EngineManifest.load(from: url)
        guard manifest.runs(onMacOS: EngineManifest.currentMacOS) else {
            throw HighballError.invalid("\(manifest.id) needs macOS \(manifest.minMacOS) or newer")
        }
        let throttle = ProgressThrottle()
        let progress: DownloadProgress = { component, got, total in
            if let line = throttle.line(component: component, got: got, total: total) { report(line) }
        }
        // fork: D3DMetal is never unpacked; the Template is copied without it first, see D3DMetalFilter.swift
        // [Claude Sonnet 5.5, 2026-12-23]
        let store = EngineStore(paths: paths)
        let work = FileManager.default.temporaryDirectory.appending(path: "rosettaish-engine-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        var filtered = manifest
        var originals: [String: EngineManifest.Component] = [:]
        var fetchedHere: [URL] = []
        // The full archive holds D3DMetal compressed. A copy this run downloaded goes, also when the install
        // fails (the next try downloads 84 MB again, which beats keeping Apple's files); one that was already
        // there belongs to the Highball app's own cache and stays.
        defer { for archive in fetchedHere { try? FileManager.default.removeItem(at: archive) } }
        // A component that is D3DMetal itself is left out whole; the record below still lists it, which tells the app
        // the version the engine's shim was made for. [Claude Opus 5.6, 2026-12-23]
        for (name, component) in manifest.components where D3DMetalFilter.isD3DMetal(name, component) {
            originals[name] = component
            filtered.components[name] = nil
        }
        for (name, component) in filtered.components where D3DMetalFilter.applies(to: component) {
            let cache = try store.downloadFile(for: component.url)
            let hadIt = FileManager.default.fileExists(atPath: cache.path)
            let archive = try await store.download(component, name: name, progress: progress)
            if !hadIt, !component.url.isFileURL { fetchedHere.append(archive) }
            let copy = try D3DMetalFilter.copy(archive, withoutD3DMetalInto: work.appending(path: name))
            var swapped = component
            swapped.url = copy
            swapped.sha256 = try store.sha256(of: copy)
            originals[name] = component
            filtered.components[name] = swapped
        }
        let engine = try await store.install(filtered, accepted: acceptD3DMetal ? [d3dmetalLicence] : [], progress: progress)
        if !originals.isEmpty {
            // The engine's manifest records Highball's own archive again, not the temporary copy: the
            // engine then looks as any other, and Highball's update check compares the real checksum.
            let record = paths.engine(engine.id).appending(path: "manifest.json")
            var saved = try EngineManifest.load(from: record)
            for (name, component) in originals { saved.components[name] = component }
            try saved.save(to: record)
        }
        return engine.id
    }

    public static func accept(engineID: String, paths: HighballPaths = HighballPaths()) throws {
        let store = EngineStore(paths: paths)
        _ = try store.accept(license: d3dmetalLicence, engine: try store.engine(engineID))
    }

    // One line per whole percent of a component, so the app's progress bar moves without a flood
    final class ProgressThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var printed: [String: Int64] = [:]

        func line(component: String, got: Int64, total: Int64?) -> String? {
            lock.lock()
            defer { lock.unlock() }
            let step = max((total ?? 0) / 100, 1 << 20)
            let last = printed[component] ?? -step
            guard got - last >= step || got == total else { return nil }
            printed[component] = got
            return "progress \(component) \(got) \(total ?? 0)"
        }
    }
}

public enum EngineRenderers {
    // The renderers a game can be given on this engine right now, Highball's own availability rule
    public static func available(engineID: String, paths: HighballPaths = HighballPaths()) throws -> [String] {
        let engine = try EngineStore(paths: paths).engine(engineID)
        return Renderer.allCases.filter { $0.availability(in: engine) == .available }.map(\.rawValue)
    }
}
