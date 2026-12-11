// Tests for the rosettaX87 download's offline parts: the git blob id that checks Procyon's backup copy,
// and finding the two files in the release archive. If these fail, a good backup would be refused or a
// release with nested folders would look empty. [Claude Opus 5.5, 2026-12-11]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("rosettaX87 download")
struct RosettaX87Tests {

    @Test("The git blob id matches git hash-object")
    func gitBlobID() {
        #expect(RosettaX87.gitBlobID(of: Data("hello\n".utf8)) == "ce013625030ba8dba906f756967f9e9ca394464a")
    }

    @Test("Both files are found in nested folders and made executable; a missing one is refused")
    func collect() throws {
        let work = try scratchDirectory("rosettax87")
        defer { try? FileManager.default.removeItem(at: work) }
        let unpacked = work.appending(path: "unpacked/rosettax87-jit/bin")
        let staged = work.appending(path: "staged")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: unpacked.appending(path: "runtime_loader"))
        #expect(throws: StepFailure.self) {
            try RosettaX87.collect(from: work.appending(path: "unpacked"), into: staged)
        }
        try Data("b".utf8).write(to: unpacked.appending(path: "libRuntimeRosettax87"))
        let again = work.appending(path: "staged2")
        try FileManager.default.createDirectory(at: again, withIntermediateDirectories: true)
        try RosettaX87.collect(from: work.appending(path: "unpacked"), into: again)
        #expect(FileManager.default.isExecutableFile(atPath: again.appending(path: "runtime_loader").path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: again.appending(path: "libRuntimeRosettax87").path(percentEncoded: false)))
    }

    @Test("The release API's asset fields decode")
    func decode() throws {
        let json = """
        {"assets":[{"name":"rosettax87-jit-macos-arm64.tar.gz","digest":"sha256:81a4","updated_at":"2026-10-22T11:51:56Z",
        "browser_download_url":"https://github.com/Lifeisawful/rosettax87_jit/releases/download/latest/rosettax87-jit-macos-arm64.tar.gz"}]}
        """
        let release = try JSONDecoder().decode(RosettaX87.Release.self, from: Data(json.utf8))
        #expect(release.assets.first?.digest == "sha256:81a4")
        #expect(release.assets.first?.browserDownloadURL.lastPathComponent == RosettaX87.assetName)
    }
}
