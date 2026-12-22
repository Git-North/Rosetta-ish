// One downloaded add-on in the support folder (x87sidecar, MoltenVK, KosmicKrisp): fetched from its own
// author's newest GitHub release, or a pinned backup when that fails, then swapped in whole. Why shared:
// every add-on needs the same checked download, unpack, staging and swap, and the user wants nothing
// third-party in this repo, only links to the original sources with backups. [Claude Opus 5.5, 2026-12-12]

import CryptoKit
import Foundation

struct ForkAddon: Sendable {

    /// A place to get the add-on from.
    enum Source: Sendable {
        /// The newest release of a GitHub repo; the asset's SHA-256 comes from GitHub's release API. An
        /// asset ending in `*` matches by prefix, for names that carry the version (dxvk-3.2.1.tar.gz).
        case latestRelease(repo: String, asset: String)
        /// A named release of a GitHub repo (a rolling tag such as `kosmickrisp-latest`), checked like `latestRelease`.
        /// Why: the fork's own repo has app releases too, so its newest release is not the add-on's.
        /// [Claude Sonnet 5.5, 2026-12-12]
        case taggedRelease(repo: String, tag: String, asset: String)
        /// A fixed archive, pinned by SHA-256.
        case pinnedArchive(label: String, version: String, file: String, sha256: String, base: URL)
        /// Raw files at a pinned commit, each checked against its git blob id.
        case gitBlobs(label: String, version: String, files: [Mirror])
    }

    struct Mirror: Sendable {
        /// The name the file gets in the add-on folder.
        let file: String
        let gitBlob: String
        let url: URL
    }

    /// Where the installed copy came from, shown on the Status screen.
    struct Installed: Codable, Sendable, Equatable {
        let source: String
        let version: String
        let digest: String
    }

    let name: String
    let folder: String
    /// Files that must end up in the folder; looked up by name anywhere in an archive.
    let files: [String]
    let sources: [Source]
    /// Files that count as installed, when fewer than `files` (a backup source may bring only some of them).
    /// [Claude Sonnet 5.5, 2026-12-12]
    var ready: [String]? = nil
    /// Take every file that sits next to the first of `files` in an archive, not only the named ones. Why:
    /// KosmicKrisp's folder carries helper dylibs (libxcb and others) whose list changes with Mesa.
    /// [Claude Sonnet 5.5, 2026-12-12]
    var wholeFolder = false
    /// Files the user's settings live in; kept across updates.
    var keep: [String] = ["enabled"]
    /// Lays out extra files in the staged folder before it is swapped in (the trees variants copy from).
    var arrange: (@Sendable (URL) throws -> Void)? = nil

    /// The folder all add-ons live in; tests use one of their own. [Claude Opus 5.6, 2026-12-22]
    var root = SupportPaths.support.appending(path: "addons")

    var step: String { String(localized: "Download \(name)") }
    var directory: URL { root.appending(path: folder) }
    var sourceRecord: URL { directory.appending(path: "source.json") }
    var enabledFlag: URL { directory.appending(path: "enabled") }
    func path(_ file: String) -> URL { directory.appending(path: file) }

    var isInstalled: Bool {
        (ready ?? files).allSatisfy { FileManager.default.fileExists(atPath: path($0).path(percentEncoded: false)) }
    }

    var installed: Installed? {
        guard isInstalled, let data = try? Data(contentsOf: sourceRecord) else { return nil }
        return try? JSONDecoder().decode(Installed.self, from: data)
    }

    /// Whether a copy came from a backup source, because the first one failed. Why: KosmicKrisp's backup is an old
    /// driver, and the app said only "installed". [Claude Opus 5.6, 2026-12-22]
    func isBackup(_ copy: Installed) -> Bool {
        guard sources.count > 1, let first = sources.first else { return false }
        switch first {
        case let .latestRelease(repo, _), let .taggedRelease(repo, _, _): return copy.source != repo
        case let .pinnedArchive(label, _, _, _, _), let .gitBlobs(label, _, _): return copy.source != label
        }
    }

    var isEnabled: Bool { FileManager.default.fileExists(atPath: enabledFlag.path(percentEncoded: false)) }

    // The launch script reads this file; no app state is involved at launch time.
    func setEnabled(_ on: Bool) throws {
        let fm = FileManager.default
        if on {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: enabledFlag)
        } else {
            try? fm.removeItem(at: enabledFlag)
        }
    }

    /// Tries each source in order, then swaps the result in for the installed copy in one move, keeping
    /// the user's settings files. Why a swap: a launch reading the folder never sees half a copy.
    func install(
        session: URLSession = PinnedDownload.session,
        report: @Sendable (PinnedDownload.Progress) -> Void = { _ in }
    ) async throws -> Installed {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appending(path: "rosettaish-\(folder)-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }

        var got: Installed?
        var staged = work
        var lastError: Error?
        for (index, source) in sources.enumerated() {
            staged = work.appending(path: "staged-\(index)")
            do {
                try fm.createDirectory(at: staged, withIntermediateDirectories: true)
                got = try await fetch(source, into: staged, work: work, session: session, report: report)
                break
            } catch {
                AppLog.note("\(name): source \(index + 1) of \(sources.count) failed (\(error.localizedDescription))")
                lastError = error
            }
        }
        guard let got else {
            throw StepFailure(step: step, detail: lastError.map { $0.localizedDescription }
                ?? String(localized: "\(name) could not be downloaded. Please try again later."))
        }
        try arrange?(staged)
        try JSONEncoder().encode(got).write(to: staged.appending(path: "source.json"))
        for file in keep where fm.fileExists(atPath: path(file).path(percentEncoded: false)) {
            try fm.copyItem(at: path(file), to: staged.appending(path: file))
        }

        try fm.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = work.appending(path: "old")
        if fm.fileExists(atPath: directory.path(percentEncoded: false)) {
            try fm.moveItem(at: directory, to: old)
        }
        do {
            try fm.moveItem(at: staged, to: directory)
        } catch {
            if fm.fileExists(atPath: old.path(percentEncoded: false)) { try? fm.moveItem(at: old, to: directory) }
            throw StepFailure(step: step, detail: error.localizedDescription)
        }
        return got
    }

    func fetch(
        _ source: Source, into staged: URL, work: URL, session: URLSession,
        report: @Sendable (PinnedDownload.Progress) -> Void
    ) async throws -> Installed {
        switch source {
        case let .latestRelease(repo, assetName):
            return try await fetchRelease(repo: repo, path: "latest", asset: assetName, into: staged, work: work, session: session, report: report)

        case let .taggedRelease(repo, tag, assetName):
            return try await fetchRelease(repo: repo, path: "tags/\(tag)", asset: assetName, into: staged, work: work, session: session, report: report)

        case let .pinnedArchive(label, version, file, sha256, base):
            let archive = try await PinnedDownload.obtain(
                file: file, sha256: sha256, bases: [base],
                into: work, step: step, from: "GitHub", session: session, report: report)
            try unpack(archive, work: work, into: staged)
            return Installed(source: label, version: version, digest: "sha256:" + sha256)

        case let .gitBlobs(label, version, mirrors):
            for mirror in mirrors {
                report(.fetching(host: mirror.url.host() ?? "GitHub"))
                let (data, response) = try await session.data(from: mirror.url)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      Self.gitBlobID(of: data) == mirror.gitBlob else {
                    throw StepFailure(step: step, detail: String(localized: "\(name) from \(label) did not match its pinned copy."))
                }
                let target = staged.appending(path: mirror.file)
                try data.write(to: target)
                try Self.finish(target)
            }
            return Installed(source: label, version: version, digest: mirrors.first?.gitBlob ?? "")
        }
    }

    // The release API names the asset's URL and sha256; PinnedDownload refuses a file that differs.
    // Why a helper: the latest and the tagged release differ only in the API path. [Claude Sonnet 5.5, 2026-12-12]
    func fetchRelease(
        repo: String, path: String, asset assetName: String, into staged: URL, work: URL, session: URLSession,
        report: @Sendable (PinnedDownload.Progress) -> Void
    ) async throws -> Installed {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/\(path)")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw StepFailure(step: step, detail: String(localized: "GitHub did not list the \(name) release."))
        }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard let asset = release.assets.first(where: { Self.asset($0.name, matches: assetName) }),
              let digest = asset.digest, digest.hasPrefix("sha256:") else {
            throw StepFailure(step: step, detail: String(localized: "The \(name) release has no checked download."))
        }
        let archive = try await PinnedDownload.obtain(
            file: asset.name, sha256: String(digest.dropFirst("sha256:".count)),
            bases: [asset.browserDownloadURL.deletingLastPathComponent()],
            into: work, step: step, from: "GitHub", session: session, report: report)
        try unpack(archive, work: work, into: staged)
        return Installed(source: repo, version: release.tagName, digest: digest)
    }

    // A .zip matches too, and a debug-symbols archive never does. Why: MetalStream ships MetalStream-<v>.zip next
    // to MetalStream-<v>-debug-symbols.zip; bsdtar unpacks a zip like a tar. [Claude Opus 5.5, 2026-12-13]
    static func asset(_ name: String, matches wanted: String) -> Bool {
        guard wanted.hasSuffix("*") else { return name == wanted }
        return name.hasPrefix(String(wanted.dropLast())) && (name.hasSuffix(".tar.gz") || name.hasSuffix(".zip"))
            && !name.contains("debug-symbols")
    }

    // bsdtar reads .tar, .tar.gz and .tar.xz with plain -x.
    func unpack(_ archive: URL, work: URL, into staged: URL) throws {
        let unpacked = work.appending(path: "unpacked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try Shell.check("/usr/bin/tar", ["-xf", archive.path(percentEncoded: false), "-C", unpacked.path(percentEncoded: false)])
        try collect(from: unpacked, into: staged)
    }

    // An archive's layout may change between releases, so each file is looked up anywhere in it, the
    // shallowest match first: by name, or by the end of its path when the name has a folder in it
    // (x64/d3d11.dll and x32/d3d11.dll). Every file is found before any is moved, so a refused archive
    // leaves nothing half moved.
    func collect(from unpacked: URL, into staged: URL) throws {
        let fm = FileManager.default
        let found = (fm.enumerator(at: unpacked, includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL } ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.pathComponents.count < $1.pathComponents.count }
        var sources = try files.map { file in
            let match = found.first { url in
                file.contains("/") ? url.path(percentEncoded: false).hasSuffix("/" + file) : url.lastPathComponent == file
            }
            guard let source = match else {
                throw StepFailure(step: step, detail: String(localized: "The \(name) download has no \(file)."))
            }
            return (file, source)
        }
        // Whole-folder add-ons also take every sibling of the first named file; the list is complete before
        // anything moves, so a refused archive still leaves nothing half moved. [Claude Sonnet 5.5, 2026-12-12]
        if wholeFolder, let first = sources.first?.1 {
            let folder = first.deletingLastPathComponent().path(percentEncoded: false)
            let named = Set(sources.map(\.0))
            for url in found where url.deletingLastPathComponent().path(percentEncoded: false) == folder
                && !named.contains(url.lastPathComponent) {
                sources.append((url.lastPathComponent, url))
            }
        }
        for (file, source) in sources {
            let target = staged.appending(path: file)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: source, to: target)
            try Self.finish(target)
        }
    }

    // Executable bits for programs and libraries alike. Why `xattr -c`: a quarantine flag would make macOS
    // ask before Wine can load the file, in the middle of a game's launch.
    static func finish(_ file: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path(percentEncoded: false))
        try? Shell.check("/usr/bin/xattr", ["-c", file.path(percentEncoded: false)])
    }

    /// git's object id for a file: SHA-1 of "blob <size>\0" and the bytes.
    static func gitBlobID(of data: Data) -> String {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(data.count)\0".utf8))
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    struct Release: Decodable {
        let tagName: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case assets
            case tagName = "tag_name"
        }
    }

    struct Asset: Decodable {
        let name: String
        let digest: String?
        let browserDownloadURL: URL

        enum CodingKeys: String, CodingKey {
            case name, digest
            case browserDownloadURL = "browser_download_url"
        }
    }
}
