// Tests for Fork/CompactBackup.swift: the method chosen per drive, .tar.xz archives, git snapshots and the
// backup list. A failure means backups off APFS would be lost, wrong, unlisted or impossible to delete.
// [Claude Opus 5.5, 2026-12-12]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Compact prefix backups")
struct CompactBackupTests {

    // Breaks if APFS stops using clones, or a drive without them skips git or the question.
    @Test("Each drive and tools state gets the right method")
    func planCoversEveryCase() {
        let git = URL(filePath: "/Library/Developer/CommandLineTools/usr/bin/git")
        #expect(CompactBackup.plan(clones: true, git: git, declined: false) == .clone)
        #expect(CompactBackup.plan(clones: true, git: nil, declined: true) == .clone)
        #expect(CompactBackup.plan(clones: false, git: git, declined: true) == .git(git))
        #expect(CompactBackup.plan(clones: false, git: nil, declined: false) == .askAboutTools)
        #expect(CompactBackup.plan(clones: false, git: nil, declined: true) == .archive)
    }

    // Breaks if either way of packing (xz tool at -9e, or tar's own xz at level 9) loses files or is not
    // real xz. [Claude Opus 5.5, 2026-12-12]
    @Test("Both xz paths pack the prefix at the highest level and unpack whole", arguments: [true, false])
    func bothXzPaths(useTool: Bool) throws {
        let tool = CompactBackup.xzTool()
        if useTool && tool == nil { return }
        let dir = try scratchDirectory("compact-xz-\(useTool)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefix = try scratchPrefix(in: dir)
        try fillPrefix(prefix)
        let archive = dir.appending(path: "packed.tar.xz")
        try CompactBackup.compress(folder: prefix.root, item: "pfx", into: archive, xz: useTool ? tool : nil)
        let magic = try FileHandle(forReadingFrom: archive).read(upToCount: 6)
        #expect(magic == Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]))
        let out = dir.appending(path: "out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Shell.check("/usr/bin/tar", ["-xf", archive.path(percentEncoded: false), "-C", out.path(percentEncoded: false)])
        try expectSameAsFilled(out.appending(path: "pfx"))
    }

    // Breaks if an archive is misnamed, unlisted, missing files, links or empty folders, or not deletable.
    @Test("An archive holds the whole prefix, is listed with its date, and deletes cleanly")
    func archiveRoundTrip() throws {
        let dir = try scratchDirectory("compact-archive")
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefix = try scratchPrefix(in: dir)
        try fillPrefix(prefix)
        let taken = try #require(PrefixStore.backupClock().date(from: "20260101-120000"))

        let made = try #require(try CompactBackup.backUp(prefix, now: taken, method: .archive))
        let again = try #require(try CompactBackup.backUp(prefix, now: taken, method: .archive))

        #expect(made.lastPathComponent == "pfx.previous-20260101-120000.tar.xz")
        #expect(again.lastPathComponent == "pfx.previous-20260101-120000-2.tar.xz")
        let listed = PrefixStore.backupDetails(of: prefix).filter { CompactBackup.isArchive($0.url) }
        #expect(listed.count == 2)
        #expect(listed.allSatisfy { $0.taken == taken && $0.bytes > 0 })

        let out = dir.appending(path: "out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Shell.check("/usr/bin/tar", ["-xf", made.path(percentEncoded: false), "-C", out.path(percentEncoded: false)])
        try expectSameAsFilled(out.appending(path: "pfx"))

        try PrefixTools.deleteBackup(made)
        #expect(!FileManager.default.fileExists(atPath: made.path(percentEncoded: false)))
        #expect(PrefixStore.backupDetails(of: prefix).filter { CompactBackup.isArchive($0.url) }.count == 1)
    }

    // Breaks if snapshots aren't separate, can't be opened as they were, or deleting one loses the other.
    @Test("Git snapshots keep each state, open as folders, and delete one at a time",
          .enabled(if: CompactBackup.gitTool() != nil, "needs Apple's Command Line Tools"))
    func gitSnapshots() throws {
        let git = try #require(CompactBackup.gitTool())
        let dir = try scratchDirectory("compact-git")
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefix = try scratchPrefix(in: dir)
        try fillPrefix(prefix)
        let first = try #require(PrefixStore.backupClock().date(from: "20260101-120000"))
        let second = try #require(PrefixStore.backupClock().date(from: "20260102-120000"))

        let one = try #require(try CompactBackup.backUp(prefix, now: first, method: .git(git)))
        try writeText("changed", to: prefix.pfx.appending(path: "user.reg"))
        let two = try #require(try CompactBackup.backUp(prefix, now: second, method: .git(git)))

        let listed = PrefixStore.backupDetails(of: prefix).filter { CompactBackup.isSnapshot($0.url) }
        #expect(listed.map(\.url.lastPathComponent).sorted()
            == ["pfx.previous-20260101-120000", "pfx.previous-20260102-120000"])
        #expect(listed.map(\.taken).contains(first))
        // The store's size shows once, on the newest snapshot
        #expect(listed.filter { $0.bytes > 0 }.map(\.url) == [two])

        let opened = try CompactBackup.extract(one)
        #expect(opened.lastPathComponent == "pfx.extracted-20260101-120000")
        try expectSameAsFilled(opened)
        #expect(PrefixStore.backups(of: prefix).isEmpty) // the opened folder is not counted as a backup

        try PrefixTools.deleteBackup(one)
        #expect(PrefixStore.backupDetails(of: prefix).filter { CompactBackup.isSnapshot($0.url) }.map(\.url) == [two])
        let reopened = try CompactBackup.extract(two)
        #expect(try String(contentsOf: reopened.appending(path: "user.reg"), encoding: .utf8) == "changed")

        try PrefixTools.deleteBackup(two)
        #expect(!FileManager.default.fileExists(atPath: CompactBackup.repo(of: prefix).path(percentEncoded: false)))
    }

    // Breaks if the list needs git to read packed tags, so snapshots vanish once the tools are removed.
    // Fails if a snapshot changes or leaves out files because of a mod's .gitattributes, also in a store made before
    // that was handled, or if a prefix with a cloned mod gets a snapshot that lacks it. [Claude Opus 5.6, 2026-12-22]
    @Test("Backups keep every byte of mods that come from git", .enabled(if: CompactBackup.gitTool() != nil))
    func gitMods() throws {
        let scratch = try scratchDirectory("compact-gitmods")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let git = try #require(CompactBackup.gitTool())
        let fm = FileManager.default
        let prefix = try scratchPrefix(in: scratch)
        let mod = prefix.pfx.appending(path: "drive_c/mod")
        try fm.createDirectory(at: mod, withIntermediateDirectories: true)
        try Data("* text=auto\nsecret.txt export-ignore\n".utf8).write(to: mod.appending(path: ".gitattributes"))
        let config = Data("a\r\nb\r\n".utf8)
        try config.write(to: mod.appending(path: "save.cfg"))
        try Data("s".utf8).write(to: mod.appending(path: "secret.txt"))
        let first = Date(timeIntervalSince1970: 1_780_000_000)
        _ = try #require(try CompactBackup.backUp(prefix, now: first, method: .git(git)))
        // As a store from before: no attributes, and an index that holds the changed copy
        let repo = CompactBackup.repo(of: prefix)
        try fm.removeItem(at: repo.appending(path: "info/attributes"))
        try fm.removeItem(at: repo.appending(path: "index"))
        try CompactBackup.runGit(git, ["--git-dir=\(repo.path(percentEncoded: false))",
                                       "--work-tree=\(prefix.pfx.path(percentEncoded: false))", "add", "-A", "-f", "."])
        let backup = try #require(try CompactBackup.backUp(prefix, now: first.addingTimeInterval(60), method: .git(git)))
        #expect(CompactBackup.isSnapshot(backup))
        let folder = try CompactBackup.extract(backup)
        #expect(try Data(contentsOf: folder.appending(path: "drive_c/mod/save.cfg")) == config)
        #expect(fm.fileExists(atPath: folder.appending(path: "drive_c/mod/secret.txt").path(percentEncoded: false)))

        try fm.createDirectory(at: mod.appending(path: ".git"), withIntermediateDirectories: true)
        let whole = try #require(try CompactBackup.backUp(prefix, now: first.addingTimeInterval(120), method: .git(git)))
        #expect(CompactBackup.isArchive(whole))
    }

    @Test("Tags are read from loose and packed refs without git")
    func tagsWithoutGit() throws {
        let dir = try scratchDirectory("compact-tags")
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = dir.appending(path: CompactBackup.repoName)
        try writeText("abc\n", to: repo.appending(path: "refs/tags/pfx.previous-20260103-090000"))
        try writeText("""
            # pack-refs with: peeled fully-peeled sorted
            d841e24a79d86f6a47cf9447a1c2515cb27d0bec refs/tags/pfx.previous-20260101-120000
            ^0000000000000000000000000000000000000000
            1111111111111111111111111111111111111111 refs/tags/someone-else
            """, to: repo.appending(path: "packed-refs"))

        #expect(CompactBackup.tags(in: repo) == ["pfx.previous-20260101-120000", "pfx.previous-20260103-090000"])
    }

    // A prefix with a file, a link and an empty folder: the three things a copy most often drops.
    private func fillPrefix(_ prefix: WinePrefix) throws {
        let fm = FileManager.default
        try writeText("save", to: prefix.pfx.appending(path: "user.reg"))
        try writeText("dll", to: prefix.pfx.appending(path: "drive_c/windows/system32/a.dll"))
        try fm.createDirectory(at: prefix.pfx.appending(path: "drive_c/users/Public/Desktop"),
                               withIntermediateDirectories: true)
        try fm.createDirectory(at: prefix.pfx.appending(path: "dosdevices"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: prefix.pfx.appending(path: "dosdevices/c:").path(percentEncoded: false),
                                  withDestinationPath: "../drive_c")
    }

    private func expectSameAsFilled(_ pfx: URL) throws {
        let fm = FileManager.default
        #expect(try String(contentsOf: pfx.appending(path: "user.reg"), encoding: .utf8) == "save")
        #expect(try String(contentsOf: pfx.appending(path: "drive_c/windows/system32/a.dll"), encoding: .utf8) == "dll")
        var isDirectory: ObjCBool = false
        #expect(fm.fileExists(atPath: pfx.appending(path: "drive_c/users/Public/Desktop").path(percentEncoded: false),
                              isDirectory: &isDirectory) && isDirectory.boolValue)
        #expect(try fm.destinationOfSymbolicLink(atPath: pfx.appending(path: "dosdevices/c:").path(percentEncoded: false))
            == "../drive_c")
    }
}
