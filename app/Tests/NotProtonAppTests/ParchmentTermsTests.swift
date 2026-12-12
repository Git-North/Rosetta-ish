// Tests for the terms links under the Parchment Details panels. If these fail: a panel about a third-party part
// lost its terms link, or a link is not an https page on the expected site. [Claude Opus 5.5, 2026-12-12]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Parchment terms links")
struct ParchmentTermsTests {

    private let items: [(ParchmentTab, String)] = [
        (.steam, "steam"), (.steam, "troubleshooting"),
        (.engines, "crossover"), (.engines, "highball"), (.engines, "metalsharp"), (.engines, "whisky"),
        (.addons, "x87sidecar"), (.addons, "moltenvk"), (.addons, "kosmickrisp"), (.addons, "dxvk"), (.addons, "metalstream"), (.addons, "d3dmetal"),
        (.prefixes, "prefixes"),
    ]

    @Test("Every panel about a third-party part has its terms, as https links on the right sites")
    func linksPresent() {
        let hosts: Set<String> = ["store.steampowered.com", "www.codeweavers.com", "github.com", "gitlab.winehq.org",
                                  "docs.mesa3d.org", "developer.apple.com"]
        for (tab, item) in items {
            let links = ParchmentTerms.links(tab: tab, item: item)
            #expect(!links.isEmpty, "\(tab) \(item) has no terms link")
            #expect(Set(links.map(\.id)).count == links.count, "\(tab) \(item) lists a link twice")
            for link in links {
                #expect(link.url.scheme == "https", "\(link.url)")
                #expect(hosts.contains(link.url.host() ?? ""), "\(link.url)")
            }
        }
    }

    @Test("Panels with nothing third-party show no terms")
    func noLinks() {
        #expect(ParchmentTerms.links(tab: .steam, item: "about").isEmpty)
        #expect(ParchmentTerms.links(tab: .prefixes, item: "backups").isEmpty)
        #expect(ParchmentTerms.links(tab: .plugins, item: "plugins").isEmpty)
    }
}
