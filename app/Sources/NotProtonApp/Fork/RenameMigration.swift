// Carries an install made under the old names (protonish, Proton-ish) over to Rosetta-ish's visible names.
// Why: the support folder, the Steam dylib, the Steam backup and the signing certificate all said "protonish" or
// "Proton-ish", and an installed Proton-ish still uses its own copies. Every step here COPIES, or edits our own
// copy; nothing Proton-ish owns is moved, renamed or deleted. Upstream files only call in with one-line
// `fork:` hooks. [Claude Sonnet 5.5, 2026-12-13]

import Foundation

enum RenameMigration {

    static let legacySupportDirName = "protonish"
    static let legacyBundlesFile = "protonish-steam-bundles.json"
    static let legacyPlistBackupName = "Info.plist.before-protonish"

    // Runs before anything reads the support folder (first line of Launch.main). Each step stands alone, so
    // one failing does not stop the others, and each does nothing once its target exists.
    // [Claude Sonnet 5.5, 2026-12-13]
    static func run(applicationSupport: URL = SupportPaths.applicationSupport,
                    caches: URL = SupportPaths.home.appending(path: "Library/Caches")) {
        let support = applicationSupport.appending(path: SupportPaths.supportDirName)
        if copyFolder(from: applicationSupport.appending(path: legacySupportDirName), to: support) == .copied {
            AppLog.note("rename: copied the \(legacySupportDirName) support folder to \(SupportPaths.supportDirName)")
            renameBackupInsideCopy(support)
        }
        _ = copyFolder(from: caches.appending(path: legacySupportDirName),
                       to: caches.appending(path: SupportPaths.supportDirName))
        copyFile(from: applicationSupport.appending(path: legacyBundlesFile),
                 to: applicationSupport.appending(path: "rosettaish-steam-bundles.json"))
    }

    enum CopyOutcome: Equatable { case copied, alreadyThere, nothingToCopy, failed }

    // An APFS clone, so near free, and a copy rather than a move because Proton-ish still reads the old folder.
    // Copied to a side name first and moved into place, so an interrupted copy never looks finished.
    // Absolute symlinks inside the copy still point at the old folder (not tested against a real prefix); the
    // launcher relinks the fonts on every start. [Claude Sonnet 5.5, 2026-12-13]
    @discardableResult
    static func copyFolder(from old: URL, to new: URL, fm: FileManager = .default) -> CopyOutcome {
        let oldPath = old.path(percentEncoded: false), newPath = new.path(percentEncoded: false)
        if fm.fileExists(atPath: newPath) { return .alreadyThere }
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: oldPath, isDirectory: &isFolder), isFolder.boolValue else { return .nothingToCopy }
        let side = new.deletingLastPathComponent().appending(path: ".\(new.lastPathComponent).copying")
        do {
            try? fm.removeItem(at: side)
            try fm.copyItem(at: old, to: side)
            try fm.moveItem(at: side, to: new)
            return .copied
        } catch {
            try? fm.removeItem(at: side)
            AppLog.note("rename: could not copy \(oldPath): \(error.localizedDescription)")
            return .failed
        }
    }

    // Same, for one file. Never replaces a file that is already there. [Claude Sonnet 5.5, 2026-12-13]
    @discardableResult
    static func copyFile(from old: URL, to new: URL, fm: FileManager = .default) -> Bool {
        guard !fm.fileExists(atPath: new.path(percentEncoded: false)),
              fm.fileExists(atPath: old.path(percentEncoded: false)) else { return false }
        do { try fm.copyItem(at: old, to: new); return true } catch {
            AppLog.note("rename: could not copy \(old.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }

    // The copy's Steam plist backup gets the new name. Why: Install only makes a backup when none exists, so
    // without this it would back up a plist that already has the insert. [Claude Sonnet 5.5, 2026-12-13]
    static func renameBackupInsideCopy(_ support: URL, fm: FileManager = .default) {
        let backups = support.appending(path: "backups")
        let old = backups.appending(path: legacyPlistBackupName)
        let new = backups.appending(path: SteamBundle.plistBackupName)
        guard fm.fileExists(atPath: old.path(percentEncoded: false)),
              !fm.fileExists(atPath: new.path(percentEncoded: false)) else { return }
        try? fm.moveItem(at: old, to: new)
    }
}
