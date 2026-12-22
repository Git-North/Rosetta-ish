// Download one hash pinned file from a list of CDN hosts

import Foundation

enum PinnedDownload {

    enum Progress: Sendable {
        case reusing
        case fetching(host: String)

        var label: String {
            switch self {
            case .reusing: String(localized: "Preparing")
            case .fetching(let host): String(localized: "Downloading from \(host)")
            }
        }
    }

    static let session = session(deadline: 30 * 60)

    /// fork: for the Wine downloads. Why: 1.5 GB in 30 minutes needs about 7 Mbit/s, so slower lines always failed.
    /// A stalled download still ends after a minute without data. [Claude Opus 5.6, 2026-12-22]
    static let longSession = session(deadline: 6 * 60 * 60)

    static func session(deadline: TimeInterval, protocols: [AnyClass] = []) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = deadline
        config.protocolClasses = protocols + (config.protocolClasses ?? [])
        return URLSession(configuration: config)
    }

    static func obtain(
        file: String,
        sha256: String,
        bases: [URL],
        into downloads: URL,
        step: String,
        from source: String = "Valve",
        session: URLSession = PinnedDownload.session,
        report: @Sendable (Progress) -> Void = { _ in },
        // fork: replaced in tests. Last, because callers pass `report` as a trailing closure. [Claude Opus 5.6, 2026-12-22]
        freeSpace: (URL) -> Int64? = DiskSpace.free(at:)
    ) async throws -> URL {
        let archive = downloads.appending(path: file)
        if Digest.sha256IfPresent(archive) == sha256 {
            report(.reusing)
            return archive
        }

        var refusals: [String] = []
        var kinds: Set<Refusal> = []
        for base in bases {
            let host = base.host() ?? base.absoluteString
            report(.fetching(host: host))
            let body: URL, response: URLResponse
            do {
                (body, response) = try await session.download(from: base.appending(path: file))
            } catch {
                // fork: a full disk is not a bad connection [Claude Opus 5.6, 2026-12-22]
                if DiskSpace.isFull(error) || (freeSpace(FileManager.default.temporaryDirectory) ?? .max) < DiskSpace.nearlyFull {
                    AppLog.note("\(file) stopped, disk full: \(error.localizedDescription)")
                    throw StepFailure(step: step, detail: DiskSpace.fullMessage)
                }
                refusals.append("\(host): \(error.localizedDescription)")
                kinds.insert(.unreachable)
                continue
            }
            defer { try? FileManager.default.removeItem(at: body) }

            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                refusals.append("\(host) answered \(http.statusCode)")
                kinds.insert(.answered)
                continue
            }

            let got = try Digest.sha256(of: body)
            guard got == sha256 else {
                refusals.append("\(host) served \(got.prefix(16)) rather than \(sha256.prefix(16))")
                kinds.insert(.mismatch)
                continue
            }

            do {
                try FileManager.default.createDirectory(
                    at: downloads, withIntermediateDirectories: true
                )
                try? FileManager.default.removeItem(at: archive)
                try FileManager.default.moveItem(at: body, to: archive)
            } catch {
                throw StepFailure(
                    step: step,
                    detail: String(localized: "\(downloads.path(percentEncoded: false)) could not be written. ")
                        + error.localizedDescription
                )
            }
            return archive
        }

        AppLog.note("\(file) refused by all \(bases.count) hosts: \(refusals.joined(separator: ". "))")
        throw StepFailure(step: step, detail: reason(kinds, from: source))
    }

    private enum Refusal {
        case unreachable
        case mismatch
        case answered
    }

    private static func reason(_ kinds: Set<Refusal>, from source: String) -> String {
        if kinds == [.mismatch] {
            return String(localized: "Something is wrong with the downloaded files. Please check for a Rosetta-ish update.")
        }
        if kinds == [.unreachable] {
            return String(localized: "Rosetta-ish could not reach \(source)'s servers. Please check your internet connection and try again.")
        }
        return String(localized: "Rosetta-ish could not download the files it needs from \(source). Please try again later.")
    }
}
