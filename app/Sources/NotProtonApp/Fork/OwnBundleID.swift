// Rosetta-ish has its own bundle id (io.github.git-north.rosetta-ish) instead of Proton-ish's. Why: with a
// shared id macOS took the two for one app: one settings file, one set of privacy permissions, and either
// could open in the other's place. This copies the settings saved under the old id once, so an existing
// install keeps them. Copied, not moved: an installed Proton-ish still reads its own. [Claude Opus 5.5, 2026-12-13]

import Foundation

enum OwnBundleID {

    static let oldID = "com.magnuspladsen.protonish"
    static let copiedKey = "RosettaIshCopiedSettingsFromProtonIsh"

    // Runs before any other setting is read (the app's first stored property). Does nothing when the app
    // still runs under the old id, or once the copy has been made. [Claude Opus 5.5, 2026-12-13]
    static func copyOldSettingsOnce(
        defaults: UserDefaults = .standard, currentID: String? = Bundle.main.bundleIdentifier, oldID: String = oldID
    ) {
        guard let currentID, currentID != oldID, !defaults.bool(forKey: copiedKey) else { return }
        let old = defaults.persistentDomain(forName: oldID) ?? [:]
        var mine = defaults.persistentDomain(forName: currentID) ?? [:]
        // Settings already made under the new id win over the old ones.
        for (key, value) in old where mine[key] == nil { mine[key] = value }
        mine[copiedKey] = true
        defaults.setPersistentDomain(mine, forName: currentID)
    }
}
