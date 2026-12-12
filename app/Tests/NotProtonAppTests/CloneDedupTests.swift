// Tests for sharing identical Wine files as APFS clones. If these fail: duplicates could stay full copies, a
// write to one copy could change another (the hardlink mistake), a symlink or a different file could be
// replaced, a file's own mode, xattrs or times could be swapped for the keeper's, or a failure partway could
// leave a file missing or half-made. Fixtures live in the temporary folder, which is on APFS on this Mac;
// nothing here touches a real engine or prefix. [Claude Opus 5.5, 2026-12-12]

import Darwin
import Foundation
import Testing

@testable import NotProtonApp

@Suite("Clone dedup")
struct CloneDedupTests {

    private let content = Data((0..<(64 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func path(_ url: URL) -> String { url.path(percentEncoded: false) }

    private func inode(_ url: URL) -> UInt64 {
        var info = stat()
        return lstat(path(url), &info) == 0 ? info.st_ino : 0
    }

    // Two engines and a prefix holding the same DLL, one same-size file with other bytes, a symlink, a small file.
    private func fixture(_ label: String) throws -> (dir: URL, roots: [CloneDedup.Root]) {
        let dir = try scratchDirectory("clonededup-\(label)")
        let engine = dir.appending(path: "engine"), runner = dir.appending(path: "runner"), prefix = dir.appending(path: "prefix")
        try write(content, to: engine.appending(path: "lib/wine/x86_64-windows/kernel32.dll"))
        try write(content, to: runner.appending(path: "lib/wine/x86_64-windows/kernel32.dll"))
        try write(content, to: prefix.appending(path: "pfx/drive_c/windows/system32/kernel32.dll"))
        var other = content
        other[100] ^= 0xff
        try write(other, to: runner.appending(path: "lib/wine/x86_64-windows/user32.dll"))
        try FileManager.default.createSymbolicLink(
            atPath: path(prefix.appending(path: "pfx/drive_c/windows/system32/link.dll")),
            withDestinationPath: path(engine.appending(path: "lib/wine/x86_64-windows/kernel32.dll")))
        try write(Data("small".utf8), to: engine.appending(path: "small.txt"))
        try write(Data("small".utf8), to: runner.appending(path: "small.txt"))
        let roots = [
            CloneDedup.Root(url: engine, label: "engine"),
            CloneDedup.Root(url: runner, label: "runner"),
            CloneDedup.Root(url: prefix, label: "prefix"),
        ]
        return (dir, roots)
    }

    @Test("Identical files become clones of one copy; symlinks, small and different files stay as they were")
    func identicalFilesBecomeClones() throws {
        let (dir, roots) = try fixture("basic")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engineDLL = roots[0].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll")
        let runnerDLL = roots[1].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll")
        let prefixDLL = roots[2].url.appending(path: "pfx/drive_c/windows/system32/kernel32.dll")
        let different = roots[1].url.appending(path: "lib/wine/x86_64-windows/user32.dll")
        let link = roots[2].url.appending(path: "pfx/drive_c/windows/system32/link.dll")
        let differentInode = inode(different)
        #expect(CloneDedup.cloneInfo(path(engineDLL)) != CloneDedup.cloneInfo(path(runnerDLL)))

        let plan = CloneDedup.scan(roots)
        #expect(plan.groups.count == 1)
        #expect(plan.groups.first?.keeper.path == path(engineDLL))
        #expect(plan.duplicateFiles == 2)
        #expect(plan.saving >= 2 * Int64(content.count))
        #expect(plan.skipped["symlink"] == 1)

        let outcome = CloneDedup.apply(plan)
        #expect(outcome.replaced == 2)
        #expect(outcome.failures.isEmpty)
        let id = CloneDedup.cloneInfo(path(engineDLL))
        #expect(id != nil)
        #expect(CloneDedup.cloneInfo(path(runnerDLL)) == id)
        #expect(CloneDedup.cloneInfo(path(prefixDLL)) == id)
        #expect(try Data(contentsOf: runnerDLL) == content)
        #expect(try Data(contentsOf: prefixDLL) == content)
        #expect(inode(different) == differentInode)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path(link)) == path(engineDLL))

        // A second scan finds nothing left: the files are already clones.
        let again = CloneDedup.scan(roots)
        #expect(again.groups.isEmpty)
        #expect(again.alreadyShared >= 2 * Int64(content.count))
    }

    @Test("Writing to one clone, in place or by replacing it, leaves the other copies unchanged")
    func writesStayInOneCopy() throws {
        let (dir, roots) = try fixture("write")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engineDLL = roots[0].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll")
        let runnerDLL = roots[1].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll")
        let prefixDLL = roots[2].url.appending(path: "pfx/drive_c/windows/system32/kernel32.dll")
        _ = CloneDedup.apply(CloneDedup.scan(roots))

        // In place, the way codesign -f or a patcher writes into an existing file.
        let handle = try FileHandle(forUpdating: runnerDLL)
        try handle.seek(toOffset: 10)
        handle.write(Data(repeating: 0xEE, count: 4096))
        try handle.close()
        // By replacing, the way an update installs a new file.
        try Data("new prefix copy".utf8).write(to: prefixDLL, options: .atomic)

        #expect(try Data(contentsOf: engineDLL) == content)
        #expect(try Data(contentsOf: runnerDLL) != content)
        #expect(try Data(contentsOf: prefixDLL) == Data("new prefix copy".utf8))
        #expect(CloneDedup.cloneInfo(path(engineDLL)) != CloneDedup.cloneInfo(path(runnerDLL)))
    }

    @Test("The replaced file keeps its own mode, xattrs and modification time, not the keeper's")
    func metadataStaysTheTargets() throws {
        let (dir, roots) = try fixture("meta")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engineDLL = path(roots[0].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll"))
        let runnerDLL = path(roots[1].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll"))
        let keeperOnly = "keeper only", targetOwn = "target own"
        #expect(setxattr(engineDLL, "org.test.keeper", keeperOnly, keeperOnly.utf8.count, 0, 0) == 0)
        #expect(setxattr(runnerDLL, "org.test.target", targetOwn, targetOwn.utf8.count, 0, 0) == 0)
        #expect(chmod(runnerDLL, 0o640) == 0)
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: runnerDLL)

        let outcome = CloneDedup.apply(CloneDedup.scan(Array(roots.prefix(2))))
        #expect(outcome.replaced == 1)

        var info = stat()
        #expect(lstat(runnerDLL, &info) == 0)
        #expect(info.st_mode & 0o7777 == 0o640)
        #expect(info.st_mtimespec.tv_sec == 1_000_000_000)
        #expect(getxattr(runnerDLL, "org.test.keeper", nil, 0, 0, 0) < 0)
        var buffer = [UInt8](repeating: 0, count: 64)
        let read = getxattr(runnerDLL, "org.test.target", &buffer, buffer.count, 0, 0)
        #expect(read == targetOwn.utf8.count)
        #expect(String(decoding: buffer.prefix(max(read, 0)), as: UTF8.self) == targetOwn)
        #expect(CloneDedup.cloneInfo(engineDLL) == CloneDedup.cloneInfo(runnerDLL))
    }

    @Test("A failure at any step leaves both files whole and no temporary file behind",
          arguments: [CloneDedup.Stage.cloned, .metadataCopied, .swapped])
    func failureMidwayLeavesFilesWhole(stage: CloneDedup.Stage) throws {
        let (dir, roots) = try fixture("fault")
        defer { try? FileManager.default.removeItem(at: dir) }
        let runnerDLL = roots[1].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll")
        let before = inode(runnerDLL)
        let plan = CloneDedup.scan(Array(roots.prefix(2)))
        let group = try #require(plan.groups.first)
        struct Injected: Error {}

        #expect(throws: Injected.self) {
            try CloneDedup.replace(group.duplicates[0], withCloneOf: group.keeper) { if $0 == stage { throw Injected() } }
        }
        #expect(try Data(contentsOf: runnerDLL) == content)
        #expect(try Data(contentsOf: URL(filePath: group.keeper.path)) == content)
        #expect(inode(runnerDLL) == before)
        let names = try FileManager.default.contentsOfDirectory(atPath: path(runnerDLL.deletingLastPathComponent()))
        #expect(!names.contains { $0.contains(CloneDedup.temporaryMarker) })
    }

    @Test("A file written after the scan is left alone")
    func changedAfterScanIsLeftAlone() throws {
        let (dir, roots) = try fixture("changed")
        defer { try? FileManager.default.removeItem(at: dir) }
        let runnerDLL = roots[1].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll")
        let plan = CloneDedup.scan(Array(roots.prefix(2)))
        var edited = content
        edited[0] ^= 1
        let handle = try FileHandle(forUpdating: runnerDLL)
        handle.write(edited)
        try handle.close()

        let outcome = CloneDedup.apply(plan)
        #expect(outcome.replaced == 0)
        #expect(outcome.leftAlone == 1)
        #expect(try Data(contentsOf: runnerDLL) == edited)
    }

    @Test("Hard-linked and open files are left alone")
    func hardLinkedAndOpenFilesAreSkipped() throws {
        let (dir, roots) = try fixture("links")
        defer { try? FileManager.default.removeItem(at: dir) }
        let prefixDLL = roots[2].url.appending(path: "pfx/drive_c/windows/system32/kernel32.dll")
        #expect(link(path(prefixDLL), path(prefixDLL.deletingLastPathComponent().appending(path: "again.dll"))) == 0)
        let runnerDLL = roots[1].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll")

        let plan = CloneDedup.scan(roots)
        #expect(plan.skipped["hard-linked"] == 1)
        #expect(plan.duplicateFiles == 1)
        let held = open(path(runnerDLL), O_RDONLY)
        defer { close(held) }
        let openNow = CloneDedup.openFiles()
        let outcome = CloneDedup.apply(plan, isOpen: { openNow.contains(CloneDedup.openKey($0)) })
        #expect(outcome.replaced == 0)
        #expect(outcome.leftAlone == 1)
    }

    @Test("A run that is told to stop changes nothing more")
    func stopEndsTheRun() throws {
        let (dir, roots) = try fixture("stop")
        defer { try? FileManager.default.removeItem(at: dir) }
        let outcome = CloneDedup.apply(CloneDedup.scan(roots), shouldStop: { "a game started" })
        #expect(outcome.replaced == 0)
        #expect(outcome.stoppedBecause == "a game started")
    }

    @Test("Leftovers of an interrupted run are removed, nothing else")
    func leftoversAreRemoved() throws {
        let (dir, roots) = try fixture("leftover")
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = roots[1].url.appending(path: "lib/wine/x86_64-windows")
        let leftover = folder.appending(path: ".kernel32.dll\(CloneDedup.temporaryMarker)123")
        try write(content, to: leftover)
        #expect(CloneDedup.scan(roots).skipped["leftover temporary file"] == 1)
        #expect(CloneDedup.removeLeftovers(in: roots) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: path(folder)).sorted() == ["kernel32.dll", "user32.dll"])
    }

    @Test("Roots come in keeper order: CrossOver and Highball read-only first, then add-ons, runners, bridge, templates, prefixes")
    func appRootsOrder() throws {
        let dir = try scratchDirectory("clonededup-roots")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let support = dir.appending(path: "protonish"), highball = dir.appending(path: "Highball")
        let crossOver = dir.appending(path: "CrossOver.app")
        let library = SteamLibrary(root: dir.appending(path: "Steam"))
        for folder in [support.appending(path: "addons/dxvk"), support.appending(path: "runners/crossover-1"),
                       support.appending(path: "bridge"), highball.appending(path: "engines/x64-a"), crossOver,
                       library.compatdata.appending(path: SupportPaths.prefixTemplateFolder),
                       library.compatdata.appending(path: "230410")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let roots = CloneDedup.appRoots(support: support, runners: support.appending(path: "runners"),
                                        highballHome: highball, crossOver: [crossOver], libraries: [library])
        #expect(roots.map(\.url.lastPathComponent)
            == ["CrossOver.app", "x64-a", "addons", "crossover-1", "bridge", SupportPaths.prefixTemplateFolder, "230410"])
        #expect(roots.map(\.writable) == [false, false, true, true, true, true, true])
    }

    @Test("A read-only root is only cloned from: its files keep their inodes, the writable copies become its clones")
    func readOnlyRootIsOnlyASource() throws {
        let (dir, roots) = try fixture("readonly")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appending(path: "CrossOver.app")
        let appDLL = app.appending(path: "Contents/SharedSupport/lib/wine/x86_64-windows/kernel32.dll")
        try write(content, to: appDLL)
        let appInode = inode(appDLL)
        let all = [CloneDedup.Root(url: app, label: "CrossOver.app", writable: false)] + roots

        let plan = CloneDedup.scan(all)
        #expect(plan.groups.count == 1)
        #expect(plan.groups.first?.keeper.path == path(appDLL))
        #expect(plan.groups.first?.duplicates.allSatisfy(\.writable) == true)
        let outcome = CloneDedup.apply(plan)
        #expect(outcome.replaced == 3)
        #expect(inode(appDLL) == appInode)
        let id = CloneDedup.cloneInfo(path(appDLL))
        #expect(CloneDedup.cloneInfo(path(roots[0].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll"))) == id)
        #expect(CloneDedup.cloneInfo(path(roots[2].url.appending(path: "pfx/drive_c/windows/system32/kernel32.dll"))) == id)

        // Even asked directly, a file in a read-only root is never replaced.
        let readOnly = CloneDedup.Entry(
            path: path(appDLL), root: 0, writable: false, size: Int64(content.count), allocated: 0,
            device: plan.groups[0].keeper.device, inode: appInode, cloneID: 0,
            ctime: plan.groups[0].keeper.ctime, mtime: plan.groups[0].keeper.mtime)
        #expect(throws: CloneDedup.Failure.self) {
            try CloneDedup.replace(readOnly, withCloneOf: plan.groups[0].duplicates[0])
        }
        #expect(inode(appDLL) == appInode)
    }

    // Every regular file under `folder` with its bytes, to compare before and after.
    private func snapshot(_ folder: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        while let url = walker?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isRegularFile == true, values.isSymbolicLink != true { files[path(url)] = try Data(contentsOf: url) }
        }
        return files
    }

    @Test("Updating one engine after sharing never changes another engine's or a prefix's files, byte for byte")
    func updatingOneEngineLeavesOthersAlone() throws {
        let (dir, roots) = try fixture("update")
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = roots[0].url, runner = roots[1].url, prefix = roots[2].url
        try write(content + content, to: engine.appending(path: "lib/wine/x86_64-unix/ntdll.so"))
        try write(content + content, to: runner.appending(path: "lib/wine/x86_64-unix/ntdll.so"))
        try write(content + content, to: engine.appending(path: "bin/wineserver"))
        try write(content + content, to: runner.appending(path: "bin/wineserver"))
        let outcome = CloneDedup.apply(CloneDedup.scan(roots))
        #expect(outcome.replaced >= 4)
        let engineBefore = try snapshot(engine), prefixBefore = try snapshot(prefix)

        // The update, every way the app or an installer writes: in place (codesign -f, the ntdll patcher), by
        // atomic replace, by truncating, by deleting, and by replacing the whole tree with a fresh clone.
        let patched = try FileHandle(forUpdating: runner.appending(path: "lib/wine/x86_64-unix/ntdll.so"))
        try patched.seek(toOffset: 4096)
        patched.write(Data(repeating: 0x90, count: 8192))
        try patched.close()
        try Data("signed again".utf8).write(to: runner.appending(path: "bin/wineserver"), options: .atomic)
        #expect(truncate(path(runner.appending(path: "lib/wine/x86_64-windows/kernel32.dll")), 10) == 0)
        try FileManager.default.removeItem(at: runner.appending(path: "small.txt"))
        let fresh = dir.appending(path: "fresh")
        try write(Data(repeating: 7, count: 100_000), to: fresh.appending(path: "lib/wine/x86_64-windows/kernel32.dll"))
        let replaced = dir.appending(path: "runner-new")
        #expect(copyfile(path(fresh), path(replaced), nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE)) == 0)
        try FileManager.default.removeItem(at: runner)
        try FileManager.default.moveItem(at: replaced, to: runner)

        #expect(try snapshot(engine) == engineBefore)
        #expect(try snapshot(prefix) == prefixBefore)
        #expect(try Data(contentsOf: engine.appending(path: "lib/wine/x86_64-windows/kernel32.dll")) == content)
    }

    @Test("A same-named file with other bytes (another version, or the user's edit) is reported and left alone")
    func differingTwinsAreReported() throws {
        let (dir, roots) = try fixture("twins")
        defer { try? FileManager.default.removeItem(at: dir) }
        var edited = content
        edited[content.count / 2] ^= 0x01
        let mine = roots[1].url.appending(path: "lib/wine/x86_64-windows/d3d11.dll")
        try write(content, to: roots[0].url.appending(path: "lib/wine/x86_64-windows/d3d11.dll"))
        try write(edited, to: mine)
        let before = inode(mine)

        let plan = CloneDedup.scan(Array(roots.prefix(2)))
        #expect(plan.differing == 2)
        #expect(plan.differingSamples.contains { $0.hasPrefix("wine/x86_64-windows/d3d11.dll") })
        #expect(!plan.groups.contains { $0.duplicates.contains { $0.path == path(mine) } || $0.keeper.path == path(mine) })
        _ = CloneDedup.apply(plan)
        #expect(inode(mine) == before)
        #expect(try Data(contentsOf: mine) == edited)
    }

    @Test("Files alike at head and tail but different in the middle are told apart by the full hash")
    func headAndTailIsOnlyAFilter() throws {
        let dir = try scratchDirectory("clonededup-middle")
        defer { try? FileManager.default.removeItem(at: dir) }
        var middle = content
        middle[content.count / 2] ^= 0xff
        try write(content, to: dir.appending(path: "a/lib/wine/x.dll"))
        try write(middle, to: dir.appending(path: "b/lib/wine/x.dll"))
        let roots = [CloneDedup.Root(url: dir.appending(path: "a"), label: "a"), CloneDedup.Root(url: dir.appending(path: "b"), label: "b")]
        let plan = CloneDedup.scan(roots)
        #expect(plan.groups.isEmpty)
        #expect(plan.differing == 2)
    }

    @Test("The byte compare right before the swap stops a replacement whose target changed since the scan")
    func directCompareCatchesALateEdit() throws {
        let (dir, roots) = try fixture("late")
        defer { try? FileManager.default.removeItem(at: dir) }
        let runnerDLL = roots[1].url.appending(path: "lib/wine/x86_64-windows/kernel32.dll")
        let group = try #require(CloneDedup.scan(Array(roots.prefix(2))).groups.first)
        var edited = content
        edited[content.count / 2] ^= 0x01
        let handle = try FileHandle(forUpdating: runnerDLL)
        handle.write(edited)
        try handle.close()
        // The same file as a fresh scan would see it, so only the byte compare can tell.
        var info = stat()
        #expect(lstat(path(runnerDLL), &info) == 0)
        let late = CloneDedup.Entry(
            path: path(runnerDLL), root: 1, writable: true, size: Int64(info.st_size), allocated: 0,
            device: info.st_dev, inode: info.st_ino, cloneID: group.duplicates[0].cloneID,
            ctime: info.st_ctimespec, mtime: info.st_mtimespec)
        #expect(throws: CloneDedup.Failure.self) { try CloneDedup.replace(late, withCloneOf: group.keeper) }
        #expect(try Data(contentsOf: runnerDLL) == edited)
    }

    @MainActor
    @Test("The app asks after an engine or add-on install, not after other runs")
    func asksOnlyAfterInstalls() {
        CloneDedup.Prompt.shared.after = nil
        CloneDedup.offer(after: DefaultTool.step)
        #expect(CloneDedup.Prompt.shared.after == nil)
        CloneDedup.offer(after: MetalSharpInstaller.step)
        #expect(CloneDedup.Prompt.shared.after == MetalSharpInstaller.step)
        CloneDedup.Prompt.shared.after = nil
        CloneDedup.offer(after: CloneDedup.step)
        #expect(CloneDedup.Prompt.shared.after == nil)
    }

    @Test("A running wineserver or a program inside a root stops the run")
    func busyReasonReadsPs() throws {
        let dir = try scratchDirectory("clonededup-ps")
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = CloneDedup.Root(url: dir.appending(path: "runner"), label: "runner")
        func ps(_ output: String) throws -> String {
            let script = dir.appending(path: "ps-\(UUID().uuidString)")
            try Data("#!/bin/sh\nprintf '%s\\n' '\(output)'\n".utf8).write(to: script)
            #expect(chmod(path(script), 0o755) == 0)
            return path(script)
        }
        #expect(CloneDedup.busyReason(roots: [root], ps: try ps("/usr/bin/true")) == nil)
        #expect(CloneDedup.busyReason(roots: [root], ps: try ps(path(root.url) + "/bin/wine64-preloader")) != nil)
        #expect(CloneDedup.busyReason(roots: [root], ps: try ps("/elsewhere/bin/wineserver")) != nil)
        #expect(CloneDedup.busyReason(roots: [root], ps: path(dir.appending(path: "missing"))) != nil)
    }
}
