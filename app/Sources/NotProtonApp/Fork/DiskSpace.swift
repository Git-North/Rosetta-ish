// Free-space checks for the fork's big downloads, and telling a full disk from a bad connection. Why: a download
// that filled the disk said the server could not be reached, so people checked their internet instead of their
// drive. [Claude Opus 5.6, 2026-12-22]

import Foundation

enum DiskSpace {

    /// Below this a failed download is put down to the disk. A guess: macOS itself struggles by then.
    static let nearlyFull: Int64 = 200_000_000

    /// Free bytes for the volume holding `url`, or nil when macOS does not say. Walks up to a folder that exists.
    /// Why "important usage": it counts space macOS frees on demand, so the check does not refuse too early.
    /// [Claude Opus 5.6, 2026-12-22]
    static func free(at url: URL) -> Int64? {
        var folder = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)), folder.pathComponents.count > 1 {
            folder.deleteLastPathComponent()
        }
        let values = try? folder.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // Drives without APFS answer 0 for important usage, so the plain figure counts there.
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// Refuses before anything is downloaded when `bytes` do not fit. [Claude Opus 5.6, 2026-12-22]
    static func require(_ bytes: Int64, at url: URL, step: String, free: (URL) -> Int64? = free(at:)) throws {
        guard let free = free(url), free < bytes else { return }
        throw StepFailure(step: step, detail: String(
            localized: "This needs about \(bytes.formatted(.byteCount(style: .file))) of free disk space, and only \(free.formatted(.byteCount(style: .file))) is free. Free up some space and try again."))
    }

    /// Whether an error, or one underneath it, means the disk is full. [Claude Opus 5.6, 2026-12-22]
    static func isFull(_ error: Error) -> Bool {
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSPOSIXErrorDomain, current.code == Int(ENOSPC) { return true }
            if current.domain == NSCocoaErrorDomain, current.code == NSFileWriteOutOfSpaceError { return true }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    static let fullMessage = String(localized: "The disk is full. Free up some space and try again.")
}
