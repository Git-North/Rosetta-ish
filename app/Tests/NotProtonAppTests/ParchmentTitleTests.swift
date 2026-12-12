// Tests for the window title on the Parchment ink bar. If these fail: the title no longer follows the open tab
// (it said "Status" on every Status tab before), or stops taking the app's name from its bundle.
// [Claude Opus 5.5, 2026-12-13]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Parchment window title")
struct ParchmentTitleTests {

    @Test("The title is the app's bundle name, an em dash, and the open tab")
    func title() throws {
        let scratch = try scratchDirectory("parchment-title")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let app = scratch.appending(path: "Named.app/Contents")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Rosetta-ish",
                                                                         "CFBundleIdentifier": "test.title.\(UUID().uuidString)"],
                                                      format: .xml, options: 0)
        try info.write(to: app.appending(path: "Info.plist"))
        let bundle = try #require(Bundle(url: scratch.appending(path: "Named.app")))
        #expect(ParchmentWindowTitle.text(for: .steam, bundle: bundle) == "Rosetta-ish — Steam")
        #expect(ParchmentWindowTitle.text(for: .engines, bundle: bundle) == "Rosetta-ish — Engines")
        #expect(ParchmentWindowTitle.text(for: .addons, bundle: bundle) == "Rosetta-ish — Add-ons")
        #expect(ParchmentWindowTitle.text(for: .prefixes, bundle: bundle) == "Rosetta-ish — Prefixes")
        #expect(ParchmentWindowTitle.text(for: .plugins, bundle: bundle) == "Rosetta-ish — Plugins")
    }
}
