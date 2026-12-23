// Tests for the free-space checks. If these fail, a full disk is reported as a connection problem again, or a big
// download starts on a disk it cannot fit on. [Claude Opus 5.6, 2026-12-22]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Disk space")
struct DiskSpaceTests {

    @Test("A full disk is recognised under other errors, and a lost connection is not one")
    func recognised() {
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        #expect(DiskSpace.isFull(full))
        #expect(DiskSpace.isFull(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotWriteToFile, userInfo: [NSUnderlyingErrorKey: full])))
        #expect(DiskSpace.isFull(CocoaError(.fileWriteOutOfSpace)))
        #expect(!DiskSpace.isFull(URLError(.notConnectedToInternet)))
    }

    @Test("Too little space is refused with both sizes, enough or unknown is let through")
    func required() throws {
        let here = URL.temporaryDirectory
        let failure = #expect(throws: StepFailure.self) { try DiskSpace.require(5_000_000_000, at: here, step: "t") { _ in 1_000_000_000 } }
        #expect(failure?.detail.contains("5") == true && failure?.detail.contains("1") == true)
        try DiskSpace.require(5_000_000_000, at: here, step: "t") { _ in 6_000_000_000 }
        try DiskSpace.require(5_000_000_000, at: here, step: "t") { _ in nil }
        #expect((DiskSpace.free(at: here.appending(path: "not/there/yet")) ?? 0) > 0)
    }

    @Test("A download that fails on a full disk says so, and says connection otherwise")
    func download() async throws {
        let work = try scratchDirectory("diskspace")
        defer { try? FileManager.default.removeItem(at: work) }
        func detail(free: Int64) async -> String? {
            await #expect(throws: StepFailure.self) {
                try await PinnedDownload.obtain(
                    file: "f", sha256: "x", bases: [URL(filePath: "/nowhere-\(UUID().uuidString)")], into: work, step: "t",
                    freeSpace: { _ in free })
            }?.detail
        }
        #expect(await detail(free: 1_000) == DiskSpace.fullMessage)
        #expect(await detail(free: 9_000_000_000)?.contains("could not reach") == true)
    }
}
