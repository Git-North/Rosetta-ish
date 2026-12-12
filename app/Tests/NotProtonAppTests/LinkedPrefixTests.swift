// Tests for linked prefixes: the launcher's functions (seed, lock, relink, cleanup), backups that follow the
// links, and Make Independent. Each test says what breaks when it fails. [Claude Opus 5.5, 2026-12-12]

import Darwin
import Foundation
import Testing
@testable import NotProtonApp

@Suite("Linked prefixes")
struct LinkedPrefixTests {

    // A master with one shareable file, locked, and a prefix linking to it with the launcher's link text.
    private func linkedPrefix(in dir: URL, master: String = "crossover-test-x86_64-unix-aaaa") throws -> (WinePrefix, URL) {
        let prefix = try scratchPrefix(in: dir)
        let masterFile = prefix.library.compatdata.appending(path: "notproton-template/masters/\(master)/drive_c/windows/system32/kernel32.dll")
        try writeText("kernel", to: masterFile)
        #expect(chflags(masterFile.path(percentEncoded: false), UInt32(UF_IMMUTABLE)) == 0)
        try writeText("save", to: prefix.pfx.appending(path: "user.reg"))
        try writeText(master + "\n", to: prefix.pfx.appending(path: LinkedPrefix.markerName))
        let link = prefix.pfx.appending(path: "drive_c/windows/system32/kernel32.dll")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: link.path(percentEncoded: false),
            withDestinationPath: "../../../../../notproton-template/masters/\(master)/drive_c/windows/system32/kernel32.dll")
        return (prefix, masterFile)
    }

    private func unlock(_ dir: URL) {
        _ = try? Shell.run("/usr/bin/chflags", ["-R", "nouchg", dir.path(percentEncoded: false)])
        try? FileManager.default.removeItem(at: dir)
    }

    // Breaks if the app cannot see the launcher's links or resolves them to the wrong master file.
    @Test("Links into a master are found and resolve to the master's file")
    func findsLinks() throws {
        let dir = try scratchDirectory("linked-find")
        defer { unlock(dir) }
        let (prefix, masterFile) = try linkedPrefix(in: dir)
        let links = LinkedPrefix.links(in: prefix.pfx)
        #expect(links.map(\.relative) == ["drive_c/windows/system32/kernel32.dll"])
        #expect(links.first?.target.resolvingSymlinksInPath() == masterFile.resolvingSymlinksInPath())
        #expect(LinkedPrefix.isLinked(prefix))
    }

    // Breaks if Make Independent leaves a link, keeps the master's lock on the copy, or touches the master.
    @Test("Make Independent swaps each link for an unlocked copy and leaves the master alone")
    func makesIndependent() throws {
        let dir = try scratchDirectory("linked-own")
        defer { unlock(dir) }
        let (prefix, masterFile) = try linkedPrefix(in: dir)
        #expect(try LinkedPrefix.makeIndependent(prefix) == 1)
        let own = prefix.pfx.appending(path: "drive_c/windows/system32/kernel32.dll")
        let values = try own.resourceValues(forKeys: [.isSymbolicLinkKey])
        #expect(values.isSymbolicLink == false)
        #expect(try String(contentsOf: own, encoding: .utf8) == "kernel")
        var info = stat()
        #expect(lstat(own.path(percentEncoded: false), &info) == 0 && info.st_flags & UInt32(UF_IMMUTABLE) == 0)
        #expect(!LinkedPrefix.isLinked(prefix))
        #expect(try String(contentsOf: masterFile, encoding: .utf8) == "kernel")
    }

    // Breaks if a .tar.xz of a linked prefix loses the note that keeps its master, or deleting it leaves the note.
    @Test("An archive of a linked prefix keeps the links and a note naming the master")
    func archiveKeepsNote() throws {
        let dir = try scratchDirectory("linked-archive")
        defer { unlock(dir) }
        let (prefix, _) = try linkedPrefix(in: dir)
        let taken = try #require(PrefixStore.backupClock().date(from: "20260101-120000"))
        let made = try #require(try CompactBackup.backUp(prefix, now: taken, method: .archive))
        let note = CompactBackup.masterNote(for: made)
        #expect(try String(contentsOf: note, encoding: .utf8) == "crossover-test-x86_64-unix-aaaa\n")
        let listing = try Shell.check("/usr/bin/tar", ["-tvf", made.path(percentEncoded: false)])
        #expect(listing.contains("kernel32.dll -> ../../../../../notproton-template/masters/"))
        try PrefixTools.deleteBackup(made)
        #expect(!FileManager.default.fileExists(atPath: note.path(percentEncoded: false)))
    }

    // Unpacks an archive into a fresh folder and returns it.
    private func unpack(_ archive: URL, in dir: URL) throws -> URL {
        let out = dir.appending(path: "out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Shell.check("/usr/bin/tar", ["-xf", archive.path(percentEncoded: false), "-C", out.path(percentEncoded: false)])
        return out
    }

    private func isLocked(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0 && info.st_flags & UInt32(UF_IMMUTABLE) != 0
    }

    // Breaks if "Include the master folder" leaves the master out, writes absolute links, links that miss the
    // bundled master, or keeps the master's lock on the unpacked files. [Claude Opus 5.5, 2026-12-13]
    @Test("Bundling puts the master in the archive with relative links to it")
    func archiveBundlesMaster() throws {
        let dir = try scratchDirectory("linked-bundle")
        defer { unlock(dir) }
        let (prefix, _) = try linkedPrefix(in: dir)
        let taken = try #require(PrefixStore.backupClock().date(from: "20260101-120000"))
        let made = try CompactBackup.archive(prefix, now: taken, links: .bundleMaster)
        #expect(!FileManager.default.fileExists(atPath: CompactBackup.masterNote(for: made).path(percentEncoded: false)))
        let out = try unpack(made, in: dir)
        let link = out.appending(path: "pfx/drive_c/windows/system32/kernel32.dll")
        let text = try FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))
        #expect(text == "../../../../master/drive_c/windows/system32/kernel32.dll")
        #expect(try String(contentsOf: link, encoding: .utf8) == "kernel")
        #expect(!isLocked(out.appending(path: "master/drive_c/windows/system32/kernel32.dll")))
        #expect(try String(contentsOf: out.appending(path: "pfx/user.reg"), encoding: .utf8) == "save")
    }

    // Breaks if "Follow links" stores links, follows links that are not into the master (z: points at /),
    // or keeps the master's lock on the unpacked files. [Claude Opus 5.5, 2026-12-13]
    @Test("Following stores the master's files in place of the links and nothing else")
    func archiveFollowsLinks() throws {
        let dir = try scratchDirectory("linked-follow")
        defer { unlock(dir) }
        let (prefix, _) = try linkedPrefix(in: dir)
        let devices = prefix.pfx.appending(path: "dosdevices")
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: devices.appending(path: "z:").path(percentEncoded: false), withDestinationPath: "/")
        let taken = try #require(PrefixStore.backupClock().date(from: "20260101-120000"))
        let made = try CompactBackup.archive(prefix, now: taken, links: .follow)
        #expect(!FileManager.default.fileExists(atPath: CompactBackup.masterNote(for: made).path(percentEncoded: false)))
        let out = try unpack(made, in: dir)
        let file = out.appending(path: "pfx/drive_c/windows/system32/kernel32.dll")
        #expect(try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false)
        #expect(try String(contentsOf: file, encoding: .utf8) == "kernel")
        #expect(!isLocked(file))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: out.appending(path: "pfx/dosdevices/z:").path(percentEncoded: false)) == "/")
        #expect(try String(contentsOf: out.appending(path: "pfx/user.reg"), encoding: .utf8) == "save")
    }

    // Breaks if a git snapshot of a linked prefix stores links instead of files, or the files are not kept in
    // the library's shared store. [Claude Opus 5.5, 2026-12-12]
    @Test("A git snapshot holds the master's real files, kept once in the shared store")
    func snapshotHoldsFiles() throws {
        guard let git = CompactBackup.gitTool() else { return }
        let dir = try scratchDirectory("linked-git")
        defer { unlock(dir) }
        let (prefix, _) = try linkedPrefix(in: dir)
        let taken = try #require(PrefixStore.backupClock().date(from: "20260101-120000"))
        let made = try #require(try CompactBackup.backUp(prefix, now: taken, method: .git(git)))
        let shared = LinkedPrefix.sharedStore(for: prefix)
        let alternates = try String(contentsOf: CompactBackup.repo(of: prefix).appending(path: "objects/info/alternates"), encoding: .utf8)
        #expect(alternates == "../../../notproton-template/backups.git/objects\n")
        let list = try String(contentsOf: shared.appending(path: "rosetta-ish-masters/crossover-test-x86_64-unix-aaaa"), encoding: .utf8)
        #expect(list.hasSuffix(" drive_c/windows/system32/kernel32.dll\n"))
        let opened = try CompactBackup.extract(made)
        let file = opened.appending(path: "drive_c/windows/system32/kernel32.dll")
        #expect(try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false)
        #expect(try String(contentsOf: file, encoding: .utf8) == "kernel")
        #expect(try String(contentsOf: opened.appending(path: "user.reg"), encoding: .utf8) == "save")
    }

    // Breaks if the launcher's linked-prefix functions stop linking, locking, relinking after a runner update
    // or keeping a master that a backup still needs. Runs the functions cut out of compat_run.sh.
    // [Claude Opus 5.5, 2026-12-12]
    @Test("The launcher links, locks, relinks and cleans up masters")
    func launcherFunctions() throws {
        let repo = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: repo.appending(path: "dylib/feats/compat_run.sh"), encoding: .utf8)
        let begin = try #require(script.range(of: "# fork: linked prefixes, begin"))
        let end = try #require(script.range(of: "# fork: linked prefixes, end."))
        let dir = try scratchDirectory("linked-shell")
        defer { unlock(dir) }
        try String(script[begin.lowerBound..<end.upperBound]).write(to: dir.appending(path: "funcs.sh"), atomically: true, encoding: .utf8)
        let test = #"""
        set -e
        . "$1/funcs.sh"
        log="$1/log"; : > "$log"
        compat="$1/steamapps/compatdata"; template_cache="$compat/notproton-template"
        runner_id=crossover-test-x86_64-unix; np_variant_key=""; template_dir="$template_cache/$runner_id"
        t="$template_dir/pfx"; mkdir -p "$t/drive_c/windows/system32" "$t/dosdevices"
        echo kernel > "$t/drive_c/windows/system32/kernel32.dll"; echo d3dx > "$t/drive_c/windows/system32/d3dx9_43.dll"
        echo ini > "$t/drive_c/windows/win.ini"; echo reg > "$t/system.reg"; ln -s ../drive_c "$t/dosdevices/c:"
        identity=one; np_master_ensure; first=$np_master_id
        WINEPREFIX="$compat/100/pfx"; mkdir -p "$WINEPREFIX"; np_master_seed_tree "$WINEPREFIX"
        k="$WINEPREFIX/drive_c/windows/system32/kernel32.dll"
        [ -L "$k" ] && [ "$(cat "$k")" = kernel ] || { echo "not linked"; exit 1; }
        case "$(readlink "$k")" in ../*) ;; *) echo "link not relative"; exit 1 ;; esac
        [ ! -L "$WINEPREFIX/drive_c/windows/system32/d3dx9_43.dll" ] || { echo "d3dx linked"; exit 1; }
        [ ! -L "$WINEPREFIX/drive_c/windows/win.ini" ] || { echo "ini linked"; exit 1; }
        if (echo bad > "$k") 2>/dev/null; then echo "write went through"; exit 1; fi
        echo kernel2 > "$t/drive_c/windows/system32/kernel32.dll"; identity=two
        np_master_ensure; np_master_relink
        [ "$(cat "$k")" = kernel2 ] || { echo "not relinked"; exit 1; }
        mkdir -p "$compat/100/pfx.previous-1"; echo "$first" > "$compat/100/pfx.previous-1/.rosetta-ish-master"
        np_master_sweep; [ -d "$template_cache/masters/$first" ] || { echo "kept master removed"; exit 1; }
        rm -rf "$compat/100/pfx.previous-1"
        np_master_sweep; [ ! -e "$template_cache/masters/$first" ] || { echo "unused master kept"; exit 1; }
        echo ok
        """#
        let result = try Shell.run("/bin/sh", ["-c", test, "sh", dir.path(percentEncoded: false)])
        #expect(result.stdout.hasSuffix("ok\n"), "\(result.stdout) \(result.stderr)")
    }
}
