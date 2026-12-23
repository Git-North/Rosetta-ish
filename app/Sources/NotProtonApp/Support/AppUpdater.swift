import AppKit
import Sparkle

// Update checks through Sparkle, only when Info.plist names a feed. Without one the menu opens the releases page.
// Why: the fork publishes no feed yet, so Sparkle asked "Check for updates automatically?" on the second start, then
// failed silently every day, and the menu item always ended in "Update Error!". Giving Info.plist SUFeedURL and the
// fork's own SUPublicEDKey brings Sparkle back with no code change. [Claude Opus 5.6, 2026-12-23]
@MainActor
final class AppUpdater {

    private let controller: SPUStandardUpdaterController?
    private let open: (URL) -> Void

    // `open` is replaced in tests, so none opens a browser. [Claude Opus 5.6, 2026-12-23]
    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:], open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.open = open
        #if DEBUG
        let scheduling = false
        #else
        let scheduling = true
        #endif
        controller = Self.hasFeed(info) ? SPUStandardUpdaterController(
            startingUpdater: scheduling,
            updaterDelegate: nil,
            userDriverDelegate: nil
        ) : nil
    }

    // Both keys, as a feed without the key that signs its updates can't be trusted. [Claude Opus 5.6, 2026-12-23]
    nonisolated static func hasFeed(_ info: [String: Any]) -> Bool {
        ["SUFeedURL", "SUPublicEDKey"].allSatisfy { !(info[$0] as? String ?? "").isEmpty }
    }

    // The menu says what a click does: a releases page is not an update check. [Claude Opus 5.6, 2026-12-23]
    var menuTitle: String {
        controller == nil ? String(localized: "Releases on GitHub") : String(localized: "Check for Updates…")
    }

    func check() {
        guard let controller else {
            open(ProjectLinks.releases)
            return
        }
        #if !DEBUG
        controller.checkForUpdates(nil)
        #endif
    }
}
