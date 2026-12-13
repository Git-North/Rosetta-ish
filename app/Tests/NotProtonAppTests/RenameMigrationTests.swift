// What breaks if these fail: an install made under the old names (protonish) would lose its settings when the
// app moves to the Rosetta-ish names, or Rosetta-ish would replace or delete something that belongs to an
// installed Proton-ish. Everything runs in scratch folders; none of
// it reads the real support folder, Steam or the keychain. [Claude Sonnet 5.5, 2026-12-13]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Moving an install to the Rosetta-ish names")
struct RenameMigrationTests {

    // MARK: support folder

    @Test("The old support folder is copied once; the old one stays and a second run changes nothing")
    func copiesSupportFolderOnce() throws {
        let work = try scratchDirectory("support-copy")
        defer { try? FileManager.default.removeItem(at: work) }
        let old = work.appending(path: "protonish"), new = work.appending(path: "rosetta-ish")
        try writeText("hello", to: old.appending(path: "runners/crossover-1/root/file"))
        try writeText("x", to: old.appending(path: "plugins/mine.conf"))

        #expect(RenameMigration.copyFolder(from: old, to: new) == .copied)
        #expect(try String(contentsOf: new.appending(path: "runners/crossover-1/root/file"), encoding: .utf8) == "hello")
        #expect(FileManager.default.fileExists(atPath: old.appending(path: "plugins/mine.conf").path(percentEncoded: false)),
                "the copy moved the old folder away from Proton-ish")

        try writeText("changed later", to: new.appending(path: "runners/crossover-1/root/file"))
        #expect(RenameMigration.copyFolder(from: old, to: new) == .alreadyThere)
        #expect(try String(contentsOf: new.appending(path: "runners/crossover-1/root/file"), encoding: .utf8) == "changed later")

        #expect(RenameMigration.copyFolder(from: work.appending(path: "absent"), to: work.appending(path: "other")) == .nothingToCopy)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: work.path(percentEncoded: false))
        #expect(leftovers.sorted() == ["protonish", "rosetta-ish"], "a side folder was left behind: \(leftovers)")
    }

    @Test("run copies the support folder, the caches and the Steam bundle list, and renames the plist backup in the copy")
    func runMigratesEverything() throws {
        let work = try scratchDirectory("migrate-run")
        defer { try? FileManager.default.removeItem(at: work) }
        let appSupport = work.appending(path: "Application Support"), caches = work.appending(path: "Caches")
        let old = appSupport.appending(path: "protonish")
        try writeText("protonish-highball-x64-crossover26.3-r27\n", to: old.appending(path: "default-tool"))
        try writeText("plist from before the first install", to: old.appending(path: "backups/Info.plist.before-protonish"))
        try writeText("zip", to: caches.appending(path: "protonish/valve-packages/a.zip"))
        try writeText("[\"/Applications/Steam.app\"]", to: appSupport.appending(path: "protonish-steam-bundles.json"))

        RenameMigration.run(applicationSupport: appSupport, caches: caches)

        let new = appSupport.appending(path: "rosetta-ish")
        // The tool ids keep their protonish names, so the copied files are as they were
        #expect(try String(contentsOf: new.appending(path: "default-tool"), encoding: .utf8) == "protonish-highball-x64-crossover26.3-r27\n")
        #expect(try String(contentsOf: new.appending(path: "backups/\(SteamBundle.plistBackupName)"), encoding: .utf8)
                == "plist from before the first install")
        #expect(!FileManager.default.fileExists(atPath: new.appending(path: "backups/Info.plist.before-protonish").path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: caches.appending(path: "rosetta-ish/valve-packages/a.zip").path(percentEncoded: false)))
        #expect(try String(contentsOf: appSupport.appending(path: "rosettaish-steam-bundles.json"), encoding: .utf8) == "[\"/Applications/Steam.app\"]")
        // Proton-ish's own files are as they were
        #expect(FileManager.default.fileExists(atPath: old.appending(path: "backups/Info.plist.before-protonish").path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: appSupport.appending(path: "protonish-steam-bundles.json").path(percentEncoded: false)))

        // A second run changes nothing, even after the user changed the copy
        try writeText("changed", to: new.appending(path: "default-tool"))
        RenameMigration.run(applicationSupport: appSupport, caches: caches)
        #expect(try String(contentsOf: new.appending(path: "default-tool"), encoding: .utf8) == "changed")
    }

    // MARK: per-game logs

    @Test("A log shows under the new name, and an old one opens until a launch makes a new one")
    func logNames() throws {
        let work = try scratchDirectory("logs")
        defer { try? FileManager.default.removeItem(at: work) }
        let prefix = try scratchPrefix(in: work)
        let launchers = work.appending(path: "launchers")
        #expect(PrefixLog.launch.url(for: prefix, launchers: launchers).lastPathComponent == "rosettaish-run.log")
        #expect(PrefixLog.wine.url(for: prefix, launchers: launchers).lastPathComponent == "rosettaish-wine.log")
        try writeText("old", to: prefix.root.appending(path: "protonish-run.log"))
        #expect(PrefixLog.launch.url(for: prefix, launchers: launchers).lastPathComponent == "protonish-run.log")
        try writeText("new", to: prefix.root.appending(path: "rosettaish-run.log"))
        #expect(PrefixLog.launch.url(for: prefix, launchers: launchers).lastPathComponent == "rosettaish-run.log")
    }

    // MARK: the insert in Steam

    @Test("An old protonish.dylib is Rosetta-ish's when its bytes carry the name, Proton-ish's when not, and missing when absent")
    func legacyOwner() throws {
        let work = try scratchDirectory("legacy-owner")
        defer { try? FileManager.default.removeItem(at: work) }
        // Named like the real file, since only an insert called protonish.dylib is looked at
        let ours = work.appending(path: "ours/protonish.dylib"), theirs = work.appending(path: "theirs/protonish.dylib")
        try writeText("... Couldn't find the Rosetta-ish app ...", to: ours)
        try writeText("... Couldn't find the Proton-ish app ...", to: theirs)
        #expect(LegacyInsert.owner(of: ours.path(percentEncoded: false)) == .rosettaish)
        #expect(LegacyInsert.owner(of: theirs.path(percentEncoded: false)) == .protonish)
        #expect(LegacyInsert.owner(of: work.appending(path: "gone.dylib").path(percentEncoded: false)) == .missing)
        #expect(LegacyInsert.isLegacy("/a/protonish.dylib") && !LegacyInsert.isLegacy("/b/rosettaish.dylib"))
        #expect(LegacyInsert.isReplaceable(ours.path(percentEncoded: false)))
        #expect(!LegacyInsert.isReplaceable(theirs.path(percentEncoded: false)), "Proton-ish's dylib counted as replaceable")
    }

    @Test("Steam's status treats an old Rosetta-ish insert as not installed and Proton-ish's as foreign")
    func deploymentWithOldInserts() throws {
        let work = try scratchDirectory("legacy-deployment")
        defer { try? FileManager.default.removeItem(at: work) }
        let app = work.appending(path: "Steam.app")
        let plist = SupportPaths.Steam.infoPlist(inBundle: app)
        let legacy = app.appending(path: "Contents/MacOS/protonish.dylib")
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(
            fromPropertyList: [SteamBundle.environmentKey: [SteamBundle.insertKey: legacy.path(percentEncoded: false)]],
            format: .xml, options: 0).write(to: plist)
        try writeText("Rosetta-ish", to: legacy)
        #expect(SteamBundle.deployment(bundledVersion: "1", app: app, versionFile: work.appending(path: "v")) == .notInstalled)
        try writeText("Proton-ish", to: legacy)
        #expect(SteamBundle.deployment(bundledVersion: "1", app: app, versionFile: work.appending(path: "v"))
                == .foreign(insert: legacy.path(percentEncoded: false)))
    }

    @Test("Uninstall removes an old dylib of ours and never Proton-ish's; a failed install puts it back")
    func removeAndRestore() throws {
        let work = try scratchDirectory("legacy-remove")
        defer { try? FileManager.default.removeItem(at: work) }
        let app = work.appending(path: "Steam.app"), backups = work.appending(path: "backups")
        let legacy = URL(filePath: LegacyInsert.dylibPath(in: app))
        try writeText("Proton-ish", to: legacy)
        #expect(try LegacyInsert.removeOwnDylib(in: app, files: .default) == false)
        #expect(try LegacyInsert.stashOwnDylib(in: app, into: backups) == nil)
        #expect(FileManager.default.fileExists(atPath: legacy.path(percentEncoded: false)), "Proton-ish's dylib was touched")

        try writeText("Rosetta-ish", to: legacy)
        let stashed = try LegacyInsert.stashOwnDylib(in: app, into: backups)
        #expect(!FileManager.default.fileExists(atPath: legacy.path(percentEncoded: false)))
        LegacyInsert.restore(stashed)
        #expect(try String(contentsOf: legacy, encoding: .utf8) == "Rosetta-ish")
        #expect(try LegacyInsert.removeOwnDylib(in: app, files: .default))
        #expect(!FileManager.default.fileExists(atPath: legacy.path(percentEncoded: false)))
    }

    // MARK: the signing identity

    @Test("The signing certificate has the Rosetta-ish name and is found by it, not the old name")
    func signingName() {
        #expect(LocalSigningIdentity.name == "Rosetta-ish Local Signing")
        let hash = String(repeating: "A", count: 40)
        let output = "  1) \(hash) \"Rosetta-ish Local Signing\"\n  2) \(String(repeating: "B", count: 40)) \"Proton-ish Local Signing\"\n"
        #expect(LocalSigningIdentity.hash(inFindIdentityOutput: output) == hash)
        #expect(LocalSigningIdentity.hash(inFindIdentityOutput: "  1) \(hash) \"Proton-ish Local Signing\"\n") == nil,
                "the old certificate was taken for ours")
    }
}
