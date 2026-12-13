// The old protonish.dylib in Steam's bundle. Rosetta-ish builds from before the rename put theirs there under
// that name, and so does an installed Proton-ish; only the first may be replaced. Why bytes: both used the same
// file name and plist backup, and this fork's dylib carries "Rosetta-ish" in its own text while Proton-ish's
// does not. [Claude Sonnet 5.5, 2026-12-13]

import Foundation

enum LegacyInsert {

    static let dylibName = "protonish.dylib"
    static let marker = Data("Rosetta-ish".utf8)

    enum Owner: Equatable { case missing, rosettaish, protonish }

    // Reads the file, so call it on a path that exists or accept .missing. A file that cannot be read counts as
    // Proton-ish's: wrongly refusing is safe, wrongly replacing is not.
    static func owner(of path: String) -> Owner {
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        guard let data = try? Data(contentsOf: URL(filePath: path), options: .mappedIfSafe) else { return .protonish }
        return data.range(of: marker) != nil ? .rosettaish : .protonish
    }

    static func isLegacy(_ path: String) -> Bool { URL(filePath: path).lastPathComponent == dylibName }

    // An old protonish.dylib insert this install may replace: ours, or already gone from disk.
    // [Claude Sonnet 5.5, 2026-12-13]
    static func isReplaceable(_ path: String) -> Bool { isLegacy(path) && owner(of: path) != .protonish }

    static func hasOwnDylib(in app: URL) -> Bool {
        owner(of: dylibPath(in: app)) == .rosettaish
    }

    static func dylibPath(in app: URL) -> String {
        app.appending(path: "Contents/MacOS/\(dylibName)").path(percentEncoded: false)
    }

    static func message(for path: String) -> String {
        String(localized: "Steam is set up for Proton-ish (\(path)). Rosetta-ish does not replace it. Open Proton-ish and use Uninstall or Repair Steam there, then install Rosetta-ish.") // rename: keep
    }

    // Stops an install when the insert carries Proton-ish's own dylib, with a message that says what to do.
    // [Claude Sonnet 5.5, 2026-12-13]
    static func refuseProtonish(_ insert: String, step: String) throws {
        let theirs = insert.split(separator: ":").map(String.init).first { isLegacy($0) && owner(of: $0) == .protonish }
        if let theirs { throw StepFailure(step: step, detail: message(for: theirs)) }
    }

    // Moves our old dylib out of the bundle before it is sealed again, returning where it went so a failed
    // install can put it back; nil when there is none of ours. Kept in backups/legacy-dylib so nothing is lost.
    // [Claude Sonnet 5.5, 2026-12-13]
    static func stashOwnDylib(in app: URL, into backups: URL) throws -> (from: URL, to: URL)? {
        guard hasOwnDylib(in: app) else { return nil }
        let legacy = URL(filePath: dylibPath(in: app))
        let folder = backups.appending(path: "legacy-dylib")
        let stash = folder.appending(path: dylibName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: stash)
        try WriteRefused.catching(legacy.path(percentEncoded: false)) {
            try FileManager.default.moveItem(at: legacy, to: stash)
        }
        return (legacy, stash)
    }

    static func restore(_ stashed: (from: URL, to: URL)?) {
        guard let stashed else { return }
        try? FileManager.default.moveItem(at: stashed.to, to: stashed.from)
    }

    // Uninstall: our old dylib goes with the rest; Proton-ish's never does. True when one was removed.
    // [Claude Sonnet 5.5, 2026-12-13]
    static func removeOwnDylib(in app: URL, files: FileManager) throws -> Bool {
        guard hasOwnDylib(in: app) else { return false }
        try files.removeItem(atPath: dylibPath(in: app))
        return true
    }
}
