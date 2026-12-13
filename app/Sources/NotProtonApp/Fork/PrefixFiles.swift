// The names of the two log files Rosetta-ish writes for a game, renamed from protonish-run.log and
// protonish-wine.log. Why here: the app and compat_run.sh must agree on them, and a log written before the rename
// should still open from the prefix list. The sync marker, the prefix lock and the template folder keep their
// old names on purpose (Proton-ish shares them). [Claude Sonnet 5.5, 2026-12-13]

import Foundation

enum PrefixFiles {

    static let launchLog = "rosettaish-run.log"
    static let wineLog = "rosettaish-wine.log"
    static let legacyLaunchLog = "protonish-run.log"
    static let legacyWineLog = "protonish-wine.log"

    // The new log when it exists or the old one does not; otherwise the old one. [Claude Sonnet 5.5, 2026-12-13]
    static func logURL(_ folder: URL, _ name: String, legacy: String, fm: FileManager = .default) -> URL {
        let new = folder.appending(path: name)
        if fm.fileExists(atPath: new.path(percentEncoded: false)) { return new }
        let old = folder.appending(path: legacy)
        return fm.fileExists(atPath: old.path(percentEncoded: false)) ? old : new
    }
}
