// Tests that the app only offers an update check when there is a feed to check. [Claude Opus 5.6, 2026-12-23]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Update check")
struct AppUpdaterTests {

    // Fails if Sparkle starts without a feed or without the key that signs its updates. [Claude Opus 5.6, 2026-12-23]
    @Test("a feed needs both its address and its key")
    func feedNeedsBoth() {
        #expect(!AppUpdater.hasFeed([:]))
        #expect(!AppUpdater.hasFeed(["SUFeedURL": "https://example.com/appcast.xml"]))
        #expect(!AppUpdater.hasFeed(["SUPublicEDKey": "key"]))
        #expect(!AppUpdater.hasFeed(["SUFeedURL": "", "SUPublicEDKey": "key"]))
        #expect(AppUpdater.hasFeed(["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "key"]))
    }

    // Fails if the menu promises an update check while the app has no feed. [Claude Opus 5.6, 2026-12-23]
    @Test("without a feed the menu names the releases page")
    @MainActor func menuTitle() {
        #expect(AppUpdater(info: [:]).menuTitle == "Releases on GitHub")
    }

    // Fails if a click does nothing without a feed, or opens another page than the fork's releases.
    // [Claude Opus 5.6, 2026-12-23]
    @Test("without a feed a click opens the fork's releases")
    @MainActor func opensReleases() {
        var opened: [URL] = []
        AppUpdater(info: [:], open: { opened.append($0) }).check()
        #expect(opened.map(\.absoluteString) == ["https://github.com/Git-North/Rosetta-ish/releases"])
    }

    // Fails if a feed address comes back into Info.plist without anyone publishing the feed. When there is a real feed,
    // change this test with it. [Claude Opus 5.6, 2026-12-23]
    @Test("the app ships without a feed address or upstream's key")
    func shippedPlist() throws {
        let plist = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Info.plist").standardized
        let info = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        #expect(info["CFBundleExecutable"] != nil)
        #expect(info["SUFeedURL"] == nil && info["SUPublicEDKey"] == nil)
    }
}
