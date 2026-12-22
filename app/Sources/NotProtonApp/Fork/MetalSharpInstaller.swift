// Downloads MetalSharp-Wine's arm64 release (pinned by hash) and unpacks it, so RunnerInstaller can
// copy its Wine tree out of the app. Why a download of our own: MetalSharp has no installer or
// manifest Proton-ish could drive, and the user needs neither the MetalSharp app nor CrossOver.
// [Claude Sonnet 5.5, 2026-12-04]

import Foundation

enum MetalSharpInstaller {

    static let step = String(localized: "Download MetalSharp Wine")

    struct Release: Sendable {
        let build: String
        let file: String
        let sha256: String
        let bytes: Int64
        let base: URL
    }

    // The release SupportedRunners' metalsharp build was pinned from
    static let release = Release(
        build: "11.12-fex",
        file: "MetalSharp-Wine-11.12-arm64.zip",
        sha256: "8abd54514996891dddba74f5fe0d1b80ee285efb516dda38f9a6fbb320247a56",
        bytes: 1_508_692_035,
        base: URL(string: "https://github.com/metalsharp/MetalSharp-Wine/releases/download/v11.12")!
    )

    static var build: RunnerBuild? { SupportedRunners.build(id: release.build) }

    // The peak named at fetch(into:): the zip and the unpacked app together. [Claude Opus 5.6, 2026-12-22]
    static let diskNeeded: Int64 = 5_000_000_000

    static let appName = "MetalSharp-Wine.app"

    /// Downloads the zip into `work`, unpacks it there with ditto (which keeps the app's signatures)
    /// and returns the app. The zip is deleted once unpacked, to keep the peak disk use near 5 GB
    /// rather than 6.5. The caller removes `work`.
    static func fetch(
        into work: URL,
        session: URLSession = PinnedDownload.longSession,
        report: @Sendable (PinnedDownload.Progress) -> Void = { _ in }
    ) async throws -> URL {
        let fm = FileManager.default
        try DiskSpace.require(diskNeeded, at: work, step: step) // [Claude Opus 5.6, 2026-12-22]
        let zip = try await PinnedDownload.obtain(
            file: release.file, sha256: release.sha256, bases: [release.base], into: work,
            step: step, from: "GitHub", session: session, report: report)
        let unpacked = work.appending(path: "unpacked")
        try? fm.removeItem(at: unpacked)
        try Shell.check("/usr/bin/ditto", ["-x", "-k", zip.path(percentEncoded: false), unpacked.path(percentEncoded: false)])
        try? fm.removeItem(at: zip)
        let app = unpacked.appending(path: appName)
        guard fm.fileExists(atPath: app.appending(path: "Contents/lib/wine").path(percentEncoded: false)) else {
            throw StepFailure(step: step, detail: String(localized: "The download has no \(appName) with a Wine tree in it."))
        }
        return app
    }
}
