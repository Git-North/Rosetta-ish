// Downloads Whisky's Wine libraries (frankea/Whisky release, pinned by hash) and unpacks them, so
// RunnerInstaller can copy the Wine tree out. Why a download of our own: Whisky has no installer
// Rosetta-ish could drive, and the user needs no Whisky app. Nothing of Whisky's is bundled here.
// [Claude Sonnet 5.5, 2026-12-12]

import Foundation

enum WhiskyInstaller {

    static let step = String(localized: "Download Whisky Wine")

    struct Release: Sendable {
        let build: String
        let file: String
        let sha256: String
        let bytes: Int64
        let base: URL
    }

    // The release SupportedRunners' whisky build was pinned from. The hash is GitHub's own digest of the
    // asset, checked again on this Mac (2026-12-12). [Claude Sonnet 5.5, 2026-12-12]
    static let release = Release(
        build: WhiskyRunner.build.id,
        file: "Libraries.tar.gz",
        sha256: "3eaf9e3679942b614ad7360ee99edbdb4fd4e053653d1adefa680b3d4307b852",
        bytes: 479_018_320,
        base: URL(string: "https://github.com/frankea/Whisky/releases/download/v4.8.11")!
    )

    static var build: RunnerBuild? { SupportedRunners.build(id: release.build) }

    // The peak named at fetch(into:): the tarball and the unpacked folder together. [Claude Opus 5.6, 2026-12-22]
    static let diskNeeded: Int64 = 1_800_000_000

    /// Downloads the tarball into `work`, unpacks it there with tar and returns the `Libraries` folder.
    /// The tarball is deleted once unpacked, so the peak is near 1.8 GB rather than 3. The caller removes
    /// `work`.
    static func fetch(
        into work: URL,
        session: URLSession = PinnedDownload.longSession,
        report: @Sendable (PinnedDownload.Progress) -> Void = { _ in }
    ) async throws -> URL {
        let fm = FileManager.default
        try DiskSpace.require(diskNeeded, at: work, step: step) // [Claude Opus 5.6, 2026-12-22]
        let archive = try await PinnedDownload.obtain(
            file: release.file, sha256: release.sha256, bases: [release.base], into: work,
            step: step, from: "GitHub", session: session, report: report)
        let unpacked = work.appending(path: "unpacked")
        try? fm.removeItem(at: unpacked)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try Shell.check("/usr/bin/tar", ["-xzf", archive.path(percentEncoded: false), "-C", unpacked.path(percentEncoded: false)])
        try? fm.removeItem(at: archive)
        let libraries = unpacked.appending(path: "Libraries")
        guard fm.fileExists(atPath: libraries.appending(path: "Wine/lib/wine").path(percentEncoded: false)) else {
            throw StepFailure(step: step, detail: String(localized: "The download has no Libraries folder with a Wine tree in it."))
        }
        return libraries
    }
}
