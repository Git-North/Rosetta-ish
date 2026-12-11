// rosettaX87 for the Highball runner under Rosetta: downloads Lifeisawful/rosettax87_jit's own rolling
// `latest` release (runtime_loader and libRuntimeRosettax87) into the support folder, and keeps the
// switch the launch script reads. Why the author's release: nothing third-party goes into this repo, and
// the user wants the newest build; GitHub publishes the asset's SHA-256, which is checked. Backup when
// GitHub's release can't be fetched: Procyon's copies at a pinned commit, checked by their git blob ids.
// [Claude Opus 5.5, 2026-12-11]

import CryptoKit
import Foundation

enum RosettaX87 {

    static let step = String(localized: "Download rosettaX87")

    static var directory: URL { SupportPaths.support.appending(path: "addons/rosettax87") }
    static var loader: URL { directory.appending(path: "runtime_loader") }
    static var enabledFlag: URL { directory.appending(path: "enabled") }
    static var sourceRecord: URL { directory.appending(path: "source.json") }

    static let files = ["runtime_loader", "libRuntimeRosettax87"]

    static let releaseAPI = URL(string: "https://api.github.com/repos/Lifeisawful/rosettax87_jit/releases/tags/latest")!
    static let assetName = "rosettax87-jit-macos-arm64.tar.gz"

    // Procyon (GPL-3.0) at fa0f5055f807 ships both files; ids from GitHub's tree API, 2026-12-11.
    struct Mirror: Sendable {
        let file: String
        let gitBlob: String
        let url: URL
    }

    static let procyonBase = "https://raw.githubusercontent.com/italomandara/Procyon/fa0f5055f807/Procyon/Libs/"
    static let procyon: [Mirror] = [
        Mirror(file: "runtime_loader", gitBlob: "c495aaadb72d7d93f2857643cc0cb1cdb7f90643",
               url: URL(string: procyonBase + "runtime_loader")!),
        Mirror(file: "libRuntimeRosettax87", gitBlob: "09255dcef3c10579411524583d50f21e207bdcc5",
               url: URL(string: procyonBase + "libRuntimeRosettax87")!),
    ]

    /// Where the installed copy came from, shown on the Status screen.
    struct Installed: Codable, Sendable, Equatable {
        let source: String
        let version: String
        let digest: String
    }

    static var isInstalled: Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: loader.path(percentEncoded: false))
            && fm.fileExists(atPath: directory.appending(path: "libRuntimeRosettax87").path(percentEncoded: false))
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: enabledFlag.path(percentEncoded: false))
    }

    static var installed: Installed? {
        guard isInstalled, let data = try? Data(contentsOf: sourceRecord) else { return nil }
        return try? JSONDecoder().decode(Installed.self, from: data)
    }

    // The launch script turns rosettaX87 on for every Highball game when this file exists.
    static func setEnabled(_ on: Bool) throws {
        let fm = FileManager.default
        if on {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: enabledFlag)
        } else {
            try? fm.removeItem(at: enabledFlag)
        }
    }

    /// Fetches the newest release (or the backup), then swaps it in for the installed copy in one move,
    /// keeping the switch. Why a swap: a launch reading the folder never sees half a copy.
    static func install(
        session: URLSession = PinnedDownload.session,
        report: @Sendable (PinnedDownload.Progress) -> Void = { _ in }
    ) async throws -> Installed {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appending(path: "protonish-rosettax87-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        let staged = work.appending(path: "staged")
        try fm.createDirectory(at: staged, withIntermediateDirectories: true)

        let got: Installed
        do {
            got = try await fromRelease(into: staged, work: work, session: session, report: report)
        } catch {
            AppLog.note("rosettaX87: the author's release failed (\(error.localizedDescription)), trying Procyon's copy")
            for file in files { try? fm.removeItem(at: staged.appending(path: file)) }
            got = try await fromProcyon(into: staged, session: session, report: report)
        }
        try JSONEncoder().encode(got).write(to: staged.appending(path: "source.json"))
        if isEnabled { try Data().write(to: staged.appending(path: "enabled")) }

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

    // The release API names the asset's download URL and its sha256; PinnedDownload checks the file against
    // it, so a changed or truncated file is refused.
    static func fromRelease(
        into staged: URL, work: URL, session: URLSession,
        report: @Sendable (PinnedDownload.Progress) -> Void
    ) async throws -> Installed {
        var request = URLRequest(url: releaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw StepFailure(step: step, detail: String(localized: "GitHub did not list the rosettaX87 release."))
        }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard let asset = release.assets.first(where: { $0.name == assetName }),
              let digest = asset.digest, digest.hasPrefix("sha256:") else {
            throw StepFailure(step: step, detail: String(localized: "The rosettaX87 release has no checked download."))
        }
        let sha256 = String(digest.dropFirst("sha256:".count))
        let archive = try await PinnedDownload.obtain(
            file: asset.name, sha256: sha256, bases: [asset.browserDownloadURL.deletingLastPathComponent()],
            into: work, step: step, from: "GitHub", session: session, report: report)
        let unpacked = work.appending(path: "unpacked")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try Shell.check("/usr/bin/tar", ["-xzf", archive.path(percentEncoded: false), "-C", unpacked.path(percentEncoded: false)])
        try collect(from: unpacked, into: staged)
        return Installed(source: "Lifeisawful/rosettax87_jit", version: asset.updatedAt ?? "latest", digest: digest)
    }

    // Procyon's raw files, each checked against the git blob id GitHub reported for the pinned commit.
    static func fromProcyon(
        into staged: URL, session: URLSession,
        report: @Sendable (PinnedDownload.Progress) -> Void
    ) async throws -> Installed {
        for mirror in procyon {
            report(.fetching(host: mirror.url.host() ?? "GitHub"))
            let (data, response) = try await session.data(from: mirror.url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, gitBlobID(of: data) == mirror.gitBlob else {
                throw StepFailure(step: step, detail: String(localized: "rosettaX87 could not be downloaded from its author or from Procyon. Please try again later."))
            }
            let target = staged.appending(path: mirror.file)
            try data.write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path(percentEncoded: false))
        }
        return Installed(source: "italomandara/Procyon (backup)", version: "fa0f5055f807", digest: procyon[0].gitBlob)
    }

    /// git's object id for a file: SHA-1 of "blob <size>\0" and the bytes.
    static func gitBlobID(of data: Data) -> String {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(data.count)\0".utf8))
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // The archive's layout isn't documented, so each file is looked up by name anywhere inside it.
    static func collect(from unpacked: URL, into staged: URL) throws {
        let fm = FileManager.default
        let found = (fm.enumerator(at: unpacked, includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL } ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        // Every file is looked up before any is moved, so a refused archive leaves nothing half moved.
        let sources = try files.map { file in
            guard let source = found.first(where: { $0.lastPathComponent == file }) else {
                throw StepFailure(step: step, detail: String(localized: "The rosettaX87 download has no \(file)."))
            }
            return (file, source)
        }
        for (file, source) in sources {
            let target = staged.appending(path: file)
            try fm.moveItem(at: source, to: target)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path(percentEncoded: false))
        }
    }

    struct Release: Decodable {
        let assets: [Asset]
    }

    struct Asset: Decodable {
        let name: String
        let digest: String?
        let browserDownloadURL: URL
        let updatedAt: String?

        enum CodingKeys: String, CodingKey {
            case name, digest
            case browserDownloadURL = "browser_download_url"
            case updatedAt = "updated_at"
        }
    }
}
