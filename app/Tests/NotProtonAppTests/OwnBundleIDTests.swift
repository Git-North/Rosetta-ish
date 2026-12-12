// Tests for Fork/OwnBundleID.swift: settings under Proton-ish's bundle id are copied once to the fork's own.
// [Claude Opus 5.5, 2026-12-13]

import Foundation
import Testing
@testable import NotProtonApp

@Suite("Own bundle id")
struct OwnBundleIDTests {

    // Breaks if old settings are lost, overwrite newer ones, are copied twice, or the old domain is changed.
    @Test("Old settings are copied once, newer ones win, the old domain stays")
    func copiesOnce() throws {
        let suite = "rosetta-ish-tests-\(UUID().uuidString)"
        let mine = "rosetta-ish-tests-mine-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: OwnBundleID.oldID + ".test")
            defaults.removePersistentDomain(forName: mine)
            defaults.removePersistentDomain(forName: suite)
        }
        // A stand-in old domain, so the real Proton-ish settings are never touched.
        let oldID = OwnBundleID.oldID
        defaults.setPersistentDomain(["steamAppPath": "/Old/Steam.app", "shared": "old"], forName: oldID + ".test")
        defaults.setPersistentDomain(["shared": "new"], forName: mine)

        copy(defaults: defaults, from: oldID + ".test", to: mine)
        var result = defaults.persistentDomain(forName: mine) ?? [:]
        #expect(result["steamAppPath"] as? String == "/Old/Steam.app")
        #expect(result["shared"] as? String == "new")
        #expect(result[OwnBundleID.copiedKey] as? Bool == true)

        defaults.setPersistentDomain(["steamAppPath": "/Changed.app"], forName: oldID + ".test")
        copy(defaults: defaults, from: oldID + ".test", to: mine)
        result = defaults.persistentDomain(forName: mine) ?? [:]
        #expect(result["steamAppPath"] as? String == "/Old/Steam.app")
        #expect(defaults.persistentDomain(forName: oldID + ".test")?["steamAppPath"] as? String == "/Changed.app")
    }

    // The function reads the copied flag from `defaults`, which must see the target domain; a suite with the
    // target's name does.
    private func copy(defaults: UserDefaults, from old: String, to mine: String) {
        guard let target = UserDefaults(suiteName: mine) else { return }
        OwnBundleID.copyOldSettingsOnce(defaults: target, currentID: mine, oldID: old)
    }
}
