// Apple's D3DMetal, imported once from Apple's own Game Porting Toolkit disk image and shared by the engines
// through APFS clones. Kept out of upstream's files like the rest of Fork/; the hooks are in docs/FORK-RUNNERS.md.
// Why one imported copy: the files are Apple's, under Apple's licence, so Rosetta-ish never bundles or
// downloads them itself. The user downloads the image from Apple (D3DMetalWindow.swift) or points at one they
// have, accepts the licence the image carries, and this file checks it, copies it into addons/d3dmetal and lays
// clones of it into each engine. Layout and checks follow frankea/Whisky's GPTKImporter (GPL-3.0), read for
// the layout only. [Claude Sonnet 5.5, 2026-12-12]

import Foundation
import Security

enum D3DMetalStore {

    static let step = String(localized: "Import D3DMetal")

    static var folder: URL { SupportPaths.support.appending(path: "addons/d3dmetal") }

    /// What source.json records about the image the copy came from.
    struct Source: Codable, Equatable {
        let dmg: String
        let dmgSHA256: String
        let version: String
        let importedAt: Date
    }

    static func source(in store: URL = folder) -> Source? {
        guard let data = try? Data(contentsOf: store.appending(path: "source.json")) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Source.self, from: data)
    }

    static func external(in store: URL = folder) -> URL { store.appending(path: "external") }
    static func windowsFolder(in store: URL = folder) -> URL { store.appending(path: "wine/x86_64-windows") }
    static func sharedLibrary(in store: URL = folder) -> URL { external(in: store).appending(path: "libd3dshared.dylib") }

    /// The Windows DLLs the image carries (d3d11, d3d12, dxgi and whatever else Apple puts there).
    static func dllNames(in store: URL = folder) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: windowsFolder(in: store).path(percentEncoded: false))) ?? []
        return names.filter { $0.hasSuffix(".dll") }.sorted()
    }

    /// The names games look for when Apple ships the DLSS bridge as nvngx-on-metalfx.dll (GPTK 4, and 3.0's
    /// optional copy): nvngx.dll for NGX itself and _nvngx.dll for the core Streamline loads, each with a .so
    /// half from the caller's loop. As Highball's prepareDLSSBridge does for its engines; Whisky had none, so
    /// DLSS could not load there. Nothing when nvngx.dll is already there. [Claude Opus 5.5, 2026-12-13]
    static func ngxAliases(in windows: URL) -> [(from: String, to: String)] {
        let fm = FileManager.default
        let has = { (name: String) in fm.fileExists(atPath: windows.appending(path: name).path(percentEncoded: false)) }
        guard has("nvngx-on-metalfx.dll"), !has("nvngx.dll") else { return [] }
        return [("nvngx-on-metalfx.dll", "nvngx.dll"), ("nvngx-on-metalfx.dll", "_nvngx.dll")]
    }

    /// Whether the store holds a whole import: the record, both Apple libraries and the three DLLs every game path needs.
    static func isComplete(_ store: URL = folder) -> Bool {
        let fm = FileManager.default
        func there(_ url: URL) -> Bool { fm.fileExists(atPath: url.path(percentEncoded: false)) }
        let dlls = Set(dllNames(in: store))
        return source(in: store) != nil && there(sharedLibrary(in: store))
            && there(external(in: store).appending(path: "D3DMetal.framework"))
            && D3DMetalImporter.requiredDLLs.allSatisfy(dlls.contains)
    }

    /// CFBundleShortVersionString of the framework in `external`, "3.0" or "4.0b2".
    static func frameworkVersion(inExternal external: URL) -> String? {
        let framework = external.appending(path: "D3DMetal.framework")
        for plist in ["Versions/A/Resources/Info.plist", "Resources/Info.plist"] {
            guard let data = try? Data(contentsOf: framework.appending(path: plist)),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty else { continue }
            return version
        }
        return nil
    }

    /// The leading number of a version, "4" for "4.0b2": engines only take a copy of their own major version.
    static func major(of version: String) -> Int? {
        Int(version.prefix { $0.isNumber })
    }

    // MARK: Clones

    /// A copy-on-write copy (symlinks stay symlinks), so each engine's copy costs no disk space. Falls back to a
    /// plain copy on a volume that cannot clone. Why not symlinks into the store: a runner variant copies
    /// regular files only, and a link would silently not land.
    static func clone(_ source: URL, to destination: URL) throws {
        let from = source.path(percentEncoded: false), to = destination.path(percentEncoded: false)
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var result = try Shell.run("/bin/cp", ["-c", "-R", from, to])
        if result.status != 0 { result = try Shell.run("/bin/cp", ["-R", from, to]) }
        guard result.status == 0 else {
            throw StepFailure(step: step, detail: String(localized: "Copying \(source.lastPathComponent) failed. \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
    }

    /// Replaces `target` with what `build` made in a new folder next to it, so a failure leaves the old copy alone.
    static func replace(_ target: URL, build: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let staging = target.deletingLastPathComponent().appending(path: ".\(target.lastPathComponent).new")
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do { try build(staging) } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        try? fm.removeItem(at: target)
        try fm.moveItem(at: staging, to: target)
    }

    // MARK: Versions

    /// Every version the user imported, each kept whole: `addons/d3dmetal-versions/<version>`. The one picked for Whisky
    /// is also at `folder`, where Whisky always read it; Highball engines take theirs from here. [Claude Opus 5.6, 2026-12-23] Why keep old ones: the user
    /// wanted to pick the Game Porting Toolkit version from a menu. [Claude Opus 5.5, 2026-12-12]
    static var library: URL { SupportPaths.support.appending(path: "addons/d3dmetal-versions") }

    /// A version as a folder name: "3.0", "4.0b2"; anything that is not a letter, digit, dot or dash becomes "_".
    static func slotName(_ version: String) -> String {
        String(version.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" })
    }

    /// "3.0" before "3.1", and "4.0b3" before "4.0". Why not a plain numeric compare: it takes the longer name for the
    /// newer one, so a beta would win over the release, and Highball takes the newest that fits. [Claude Opus 5.6, 2026-12-23]
    static func isOlder(_ a: String, _ b: String) -> Bool {
        func parts(_ version: String) -> (number: String, beta: String) {
            let number = String(version.prefix { $0.isNumber || $0 == "." })
            return (number, String(version.dropFirst(number.count)))
        }
        let (a, b) = (parts(a), parts(b))
        let order = a.number.compare(b.number, options: .numeric)
        if order != .orderedSame { return order == .orderedAscending }
        if a.beta.isEmpty || b.beta.isEmpty { return !a.beta.isEmpty && b.beta.isEmpty }
        return a.beta.compare(b.beta, options: .numeric) == .orderedAscending
    }

    /// The kept versions, oldest first by version number.
    static func versions(in library: URL = library) -> [Source] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: library.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }
            .map { library.appending(path: $0) }
            .filter { isComplete($0) }
            .compactMap { source(in: $0) }
            .sorted { isOlder($0.version, $1.version) }
    }

    /// Clones everything in one folder into a new one (files, folders and links as they are).
    private static func cloneContents(of from: URL, into staging: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: from.path(percentEncoded: false))
        for name in names where !name.hasPrefix(".") {
            try clone(from.appending(path: name), to: staging.appending(path: name))
        }
    }

    /// Keeps the copy in use in the library under its version, replacing an earlier import of the same version.
    /// Clones, so the kept copy costs no disk space. Also how a copy imported before versions existed gets listed.
    static func keepInLibrary(store: URL = folder, library: URL = library) throws {
        guard isComplete(store), let kept = source(in: store) else { return }
        let slot = library.appending(path: slotName(kept.version))
        if isComplete(slot), source(in: slot)?.dmgSHA256 == kept.dmgSHA256 { return }
        try replace(slot) { staging in try cloneContents(of: store, into: staging) }
    }

    /// Makes a kept version the one Whisky uses. Call shareEverywhere afterwards so the runner gets it.
    static func use(version: String, store: URL = folder, library: URL = library) throws {
        let slot = library.appending(path: slotName(version))
        guard isComplete(slot) else {
            throw StepFailure(step: step, detail: String(localized: "D3DMetal \(version) is not kept any more. Import it again."))
        }
        // An import by an app version without the library sits only in `store`, which is replaced now [Claude Opus 5.6, 2026-12-23]
        try keepInLibrary(store: store, library: library)
        try replace(store) { staging in try cloneContents(of: slot, into: staging) }
    }

    // MARK: Whisky

    static let whiskyFolder = "renderers/d3dmetal"

    /// Lays the store into a Whisky runner as `renderers/d3dmetal/{wine,external}`: the DLLs, one clone of
    /// libd3dshared.dylib under each DLL's name in x86_64-unix (what Whisky's own deploy makes as links), and a
    /// clone of Apple's `external` folder with its framework links intact. The `rosettaish-whisky-d3dmetal`
    /// variant puts `wine` over lib/wine; `external` is what the launch script points the loader at.
    /// Returns false when there is nothing to lay out. [Claude Sonnet 5.5, 2026-12-12]
    @discardableResult
    static func stageWhisky(runnerRoot: URL, store: URL = folder) throws -> Bool {
        guard isComplete(store) else { return false }
        let fm = FileManager.default
        guard fm.fileExists(atPath: runnerRoot.path(percentEncoded: false)) else { return false }
        try replace(runnerRoot.appending(path: whiskyFolder)) { staging in
            try clone(windowsFolder(in: store), to: staging.appending(path: "wine/x86_64-windows"))
            let unix = staging.appending(path: "wine/x86_64-unix")
            try fm.createDirectory(at: unix, withIntermediateDirectories: true)
            let windows = staging.appending(path: "wine/x86_64-windows")
            for alias in ngxAliases(in: windows) { try clone(windows.appending(path: alias.from), to: windows.appending(path: alias.to)) }
            // The staged folder's DLLs, aliases included, each get their .so half [Claude Opus 5.5, 2026-12-13]
            for dll in dllNames(in: staging) {
                try clone(sharedLibrary(in: store), to: unix.appending(path: String(dll.dropLast(4)) + ".so"))
            }
            try clone(external(in: store), to: staging.appending(path: "external"))
            try? fm.copyItem(at: store.appending(path: "source.json"), to: staging.appending(path: "source.json"))
        }
        return true
    }

    // MARK: Highball

    /// The D3DMetal major version an engine's timestamp shim was made for: what its manifest pins (r26 and r28 pin
    /// D3DMetal 4), else its own copy's, else Highball's default. Why the manifest first: those two also carry the
    /// Template's 3.0 when Highball installed them, and nothing at all when Rosetta-ish did. [Claude Opus 5.6, 2026-12-23]
    static func highballMajor(engineDirectory: URL) -> Int {
        if let data = try? Data(contentsOf: engineDirectory.appending(path: "manifest.json")),
           let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let component = (manifest["components"] as? [String: Any])?["d3dmetal"] as? [String: Any],
           let version = component["version"] as? String, let name = version.range(of: "D3DMetal-"),
           let pinned = major(of: String(version[name.upperBound...])) { return pinned }
        return frameworkVersion(inExternal: engineDirectory.appending(path: "frameworks/renderer/d3dmetal/external"))
            .flatMap(major(of:)) ?? D3DMetalReleases.highballDefaultMajor
    }

    /// The D3DMetal version an engine's games get: the copy in front, else the one in its frameworks, else none. [Claude Opus 5.6, 2026-12-23]
    static func versionUsed(byEngine directory: URL) -> String? {
        let front = directory.appending(path: "renderers/d3dmetal")
        return source(in: front)?.version ?? frameworkVersion(inExternal: front.appending(path: "external"))
            ?? frameworkVersion(inExternal: directory.appending(path: "frameworks/renderer/d3dmetal/external"))
    }

    /// Which version each program uses, for the Status screen: Whisky the picked one, each Highball engine its own. [Claude Opus 5.6, 2026-12-23]
    static func usage(engines: [HighballEngine] = HighballSource.discover(), store: URL = folder) -> [String] {
        let whisky = source(in: store).map { String(localized: "Whisky Wine: D3DMetal \($0.version)") }
        return [whisky].compactMap { $0 } + engines.filter(\.isUsable).map { engine in
            // Without the recorded licence Highball doesn't use a copy that is there [Claude Opus 5.6, 2026-12-23]
            if engine.d3dmetalAccepted, let version = versionUsed(byEngine: engine.directory) { return String(localized: "\(engine.displayName): D3DMetal \(version)") }
            return String(localized: "\(engine.displayName): none, import a \(highballMajor(engineDirectory: engine.directory)).x release")
        }
    }

    /// Puts a clone of an imported D3DMetal into a Highball engine as its own `renderers/d3dmetal`, which Highball
    /// prefers over the copy inside the engine's frameworks (that one stays where it is, as the backup). It is the
    /// newest imported version of the major the engine's timestamp shim was made for. Why not the version picked in the
    /// window: that pick is Whisky's, and 4.x there must not take 3.x away here (the user asked to keep the versions
    /// apart). Returns why it did nothing, or nil when a fitting copy is in. [Claude Opus 5.6, 2026-12-23]
    static func stageHighball(engineDirectory: URL, library: URL = library) throws -> String? {
        let fm = FileManager.default
        func there(_ url: URL) -> Bool { fm.fileExists(atPath: url.path(percentEncoded: false)) }
        let target = engineDirectory.appending(path: "renderers/d3dmetal")
        let ours = there(target.appending(path: "source.json"))
        // A copy Highball put there itself (r26 and r28) has no backup, so it is not replaced. [Claude Opus 5.6, 2026-12-23]
        if !ours, there(target.appending(path: "wine")) {
            return String(localized: "The engine brought its own D3DMetal, so it keeps that copy.")
        }
        let wanted = highballMajor(engineDirectory: engineDirectory)
        let imported = versions(in: library)
        guard let fitting = imported.last(where: { major(of: $0.version) == wanted }) else {
            // An earlier import that fits and is no longer kept stays: it is the only copy left. [Claude Opus 5.6, 2026-12-23]
            if isComplete(target), source(in: target).flatMap({ major(of: $0.version) }) == wanted { return nil }
            // A copy staged earlier for another version would still sit in front, so it goes. Only ours, which
            // carries source.json. [Claude Opus 5.5, 2026-12-12]
            if ours { try? fm.removeItem(at: target) }
            guard !imported.isEmpty else { return String(localized: "There is no imported D3DMetal yet.") }
            let have = imported.map(\.version).joined(separator: ", ")
            if let own = versionUsed(byEngine: engineDirectory) {
                return String(localized: "It needs D3DMetal \(wanted).x and you imported \(have), so it keeps its own \(own).")
            }
            return String(localized: "It needs D3DMetal \(wanted).x and you imported \(have), so its games have no D3DMetal. Import a \(wanted).x release too; Rosetta-ish keeps both.")
        }
        let from = library.appending(path: slotName(fitting.version))
        if source(in: target)?.dmgSHA256 == fitting.dmgSHA256, there(target.appending(path: "wine")) { return nil }
        try replace(target) { staging in
            try fm.createDirectory(at: staging.appending(path: "wine/x86_64-unix"), withIntermediateDirectories: true)
            try clone(windowsFolder(in: from), to: staging.appending(path: "wine/x86_64-windows"))
            for dll in dllNames(in: from) {
                // Highball's own layout: links to the shared library, the way its engine ships them
                try fm.createSymbolicLink(atPath: staging.appending(path: "wine/x86_64-unix/\(dll.dropLast(4)).so").path(percentEncoded: false),
                                          withDestinationPath: "../../external/libd3dshared.dylib")
            }
            try clone(external(in: from), to: staging.appending(path: "external"))
            try? fm.copyItem(at: from.appending(path: "source.json"), to: staging.appending(path: "source.json"))
        }
        return nil
    }

    /// The imported copy for every usable Highball engine, after one is downloaded (an import shares it at once,
    /// but an engine that comes later did not get it). "" when nothing was
    /// imported; else one sentence per engine, to add to the step's outcome. [Claude Opus 5.5, 2026-12-12]
    /// `store` and `share` are replaced in tests. [Claude Opus 5.6, 2026-12-23]
    static func shareWithHighball(engines: [HighballEngine] = HighballSource.discover(), store: URL = folder,
                                  share: ([HighballEngine]) -> [String] = { HighballD3DMetal.shareAll($0) }) -> String {
        guard isComplete(store) else { return "" }
        let notes = share(engines) // fork: an engine that has not accepted takes the import too, see HighballD3DMetal.swift
        return notes.isEmpty ? "" : " " + notes.joined(separator: " ")
    }

    /// Lays the store into every installed Whisky runner and every usable Highball engine, recording Apple's
    /// licence on an engine that takes it (HighballD3DMetal.share). One line per thing it did or left alone, for the Status screen and the log.
    static func shareEverywhere(runners: URL = SupportPaths.runners, engines: [HighballEngine] = HighballSource.discover(),
                                share: ([HighballEngine]) -> [String] = { HighballD3DMetal.shareAll($0) }) -> [String] {
        var notes: [String] = []
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: runners.path(percentEncoded: false))) ?? []
        for name in names.sorted() where name.hasPrefix("\(RuntimeKind.whisky.rawValue)-") && !name.contains("+") && !name.hasPrefix(".") {
            let root = runners.appending(path: name).appending(path: SupportPaths.clonedFolder)
            do {
                if try stageWhisky(runnerRoot: root) { notes.append(String(localized: "Whisky Wine: D3DMetal is in \(name).")) }
            } catch { notes.append(String(localized: "Whisky Wine: \(error.localizedDescription)")) }
        }
        // fork: no "not accepted yet" branch; the import records the licence, see HighballD3DMetal.swift [Claude Sonnet 5.5, 2026-12-23]
        return notes + share(engines)
    }
}

enum D3DMetalImporter {

    static let requiredDLLs = ["d3d11.dll", "d3d12.dll", "dxgi.dll"]

    /// What Apple's own signatures carry on these files (read from the copy Highball installed, 2026-12-12):
    /// signed by Apple's software signing chain, so `anchor apple` holds, and no team identifier. So the rule
    /// is the code's identifier plus Apple's anchor, not a team id.
    static let appleCode: [(name: String, identifier: String)] = [
        ("libd3dshared.dylib", "com.apple.libd3dshared"),
        ("D3DMetal.framework", "com.apple.D3DMetal"),
    ]

    typealias Verifier = @Sendable (_ code: URL, _ identifier: String) -> Bool

    /// Every architecture's slice must satisfy the rule: the files are x86_64 and run under Rosetta, and the
    /// default check would only look at the host's slice.
    static let isAppleSigned: Verifier = { url, identifier in
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("identifier \"\(identifier)\" and anchor apple" as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures)), requirement) == errSecSuccess
    }

    struct Inspection: Equatable {
        let imageName: String
        let imageSHA256: String
        let version: String
        let licence: String
    }

    // MARK: Mounting

    static func attach(_ image: URL) throws -> URL {
        let mountPoint = FileManager.default.temporaryDirectory.appending(path: "d3dmetal-mount-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        // DiskImage: diskutil image on macOS 26+, hdiutil on 15. Why: hdiutil is deprecated in macOS 27.
        // [Claude Opus 5.5, 2026-12-13]
        let result = try DiskImage.attach(image, at: mountPoint)
        guard result.status == 0 else {
            try? FileManager.default.removeItem(at: mountPoint)
            throw StepFailure(step: D3DMetalStore.step, detail: String(localized: "macOS could not open \(image.lastPathComponent). \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
        return mountPoint
    }

    static func detach(_ mountPoint: URL) {
        DiskImage.detach(mountPoint)  // Same as attach above. [Claude Opus 5.5, 2026-12-13]
        try? FileManager.default.removeItem(at: mountPoint)
    }

    // MARK: Finding the files

    /// The folder holding `external` and `wine`: the image's root, `lib`, or `redist/lib` (Apple's layout), also
    /// one folder down, since the volume often wraps them in a folder of its own.
    static func locatePayload(under root: URL) -> URL? {
        let fm = FileManager.default
        func isPayload(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.appending(path: "external/libd3dshared.dylib").path(percentEncoded: false))
                && fm.fileExists(atPath: url.appending(path: "wine/x86_64-windows/dxgi.dll").path(percentEncoded: false))
        }
        var bases = [root]
        let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        bases += children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        for base in bases {
            for candidate in [base, base.appending(path: "lib"), base.appending(path: "redist/lib")] where isPayload(candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Apple's licence text from the image (License.rtf or similar, at the root or beside the payload).
    static func findLicence(mountPoint: URL, payload: URL) -> URL? {
        let fm = FileManager.default
        var folders = [mountPoint]
        var up = payload
        while up.path(percentEncoded: false).count > mountPoint.path(percentEncoded: false).count {
            folders.append(up)
            up.deleteLastPathComponent()
        }
        for folder in folders {
            let names = (try? fm.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            if let hit = names.sorted().first(where: { $0.lowercased().hasPrefix("licen") && ["rtf", "txt", "html"].contains(($0 as NSString).pathExtension.lowercased()) }) {
                return folder.appending(path: hit)
            }
        }
        return nil
    }

    static func licenceText(_ file: URL) -> String {
        if file.pathExtension.lowercased() == "rtf",
           let text = try? NSAttributedString(url: file, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            return text.string
        }
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    /// Mounts the image, finds the payload in it or in an image inside it, runs `body`, and always detaches.
    static func withPayload<T>(of image: URL, depth: Int = 0, _ body: (_ payload: URL, _ licence: URL?) throws -> T) throws -> T {
        let mountPoint = try attach(image)
        defer { detach(mountPoint) }
        if let payload = locatePayload(under: mountPoint) {
            return try body(payload, findLicence(mountPoint: mountPoint, payload: payload))
        }
        guard depth < 2, let enumerator = FileManager.default.enumerator(at: mountPoint, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            throw StepFailure(step: D3DMetalStore.step, detail: String(localized: "\(image.lastPathComponent) does not hold D3DMetal (no redist/lib with external and wine in it)."))
        }
        for case let nested as URL in enumerator where nested.pathExtension.lowercased() == "dmg" {
            if let found = try? withPayload(of: nested, depth: depth + 1, body) { return found }
        }
        throw StepFailure(step: D3DMetalStore.step, detail: String(localized: "\(image.lastPathComponent) does not hold D3DMetal (no redist/lib with external and wine in it)."))
    }

    // MARK: Checks

    /// What is wrong with a payload folder, or its version when nothing is. Apple's forwarder DLLs are Wine
    /// builtins, so one that is not marked as one means this is not Apple's payload.
    static func validate(payload: URL, verify: Verifier) throws -> String {
        let fm = FileManager.default
        let external = payload.appending(path: "external")
        var missing: [String] = []
        for name in requiredDLLs where !fm.fileExists(atPath: payload.appending(path: "wine/x86_64-windows/\(name)").path(percentEncoded: false)) {
            missing.append("wine/x86_64-windows/\(name)")
        }
        for name in ["libd3dshared.dylib", "D3DMetal.framework"] where !fm.fileExists(atPath: external.appending(path: name).path(percentEncoded: false)) {
            missing.append("external/\(name)")
        }
        guard missing.isEmpty else {
            throw StepFailure(step: D3DMetalStore.step, detail: String(localized: "The image is missing \(missing.joined(separator: ", "))."))
        }
        for name in requiredDLLs {
            let dll = payload.appending(path: "wine/x86_64-windows/\(name)")
            let head = (try? FileHandle(forReadingFrom: dll)).flatMap { handle -> Data? in
                defer { try? handle.close() }
                return try? handle.read(upToCount: 0x50)
            }
            guard let head, head.count == 0x50, head[0x40..<0x50] == Data("Wine builtin DLL".utf8) else {
                throw StepFailure(step: D3DMetalStore.step, detail: String(localized: "\(name) is not a Wine builtin, so this is not Apple's payload."))
            }
        }
        guard let version = D3DMetalStore.frameworkVersion(inExternal: external) else {
            throw StepFailure(step: D3DMetalStore.step, detail: String(localized: "The framework's version cannot be read."))
        }
        for code in appleCode where !verify(external.appending(path: code.name), code.identifier) {
            throw StepFailure(step: D3DMetalStore.step, detail: String(localized: "\(code.name) is not signed by Apple, so it is refused."))
        }
        return version
    }

    // MARK: Inspect and import

    /// Mounts the image, checks it, reads Apple's licence and detaches. Nothing is copied yet.
    static func inspect(image: URL, verify: Verifier = isAppleSigned) throws -> Inspection {
        let hash = try Digest.sha256(of: image)
        return try withPayload(of: image) { payload, licence in
            let version = try validate(payload: payload, verify: verify)
            return Inspection(imageName: image.lastPathComponent, imageSHA256: hash, version: version,
                              licence: licence.map(licenceText) ?? "")
        }
    }

    /// Copies Apple's files out of the image into `store` with ditto (links and signatures intact), checks the
    /// copy again, writes source.json and swaps the copy in. Call only after the user accepted the licence.
    @discardableResult
    static func importImage(_ image: URL, store: URL = D3DMetalStore.folder, verify: Verifier = isAppleSigned) throws -> D3DMetalStore.Source {
        let hash = try Digest.sha256(of: image)
        return try withPayload(of: image) { payload, licence in
            let version = try validate(payload: payload, verify: verify)
            let source = D3DMetalStore.Source(dmg: image.lastPathComponent, dmgSHA256: hash, version: version, importedAt: Date())
            try D3DMetalStore.replace(store) { staging in
                for (from, to) in [("external", "external"), ("wine/x86_64-windows", "wine/x86_64-windows")] {
                    let destination = staging.appending(path: to)
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let copied = try Shell.run("/usr/bin/ditto", ["--noqtn", payload.appending(path: from).path(percentEncoded: false), destination.path(percentEncoded: false)])
                    guard copied.status == 0 else {
                        throw StepFailure(step: D3DMetalStore.step, detail: String(localized: "Copying \(from) failed. \(copied.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"))
                    }
                }
                if let licence { try? FileManager.default.copyItem(at: licence, to: staging.appending(path: licence.lastPathComponent)) }
                RunnerInstaller.scrubDownloadMarkers(at: staging)
                // The copy is what the engines use, so it is the copy that must pass
                _ = try validate(payload: staging, verify: verify)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(source).write(to: staging.appending(path: "source.json"))
            }
            return source
        }
    }
}
