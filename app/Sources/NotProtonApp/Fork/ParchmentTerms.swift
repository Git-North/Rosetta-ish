// The terms and licences of the third-party parts each Details panel is about, as flat ink links under the
// panel. Why: the user is liable for what Rosetta-ish itself copies, but each user is bound by the terms of
// the parts they download and run, so those terms should be one click away. Every link was fetched and
// checked on 2026-12-12 (GitHub's licence API for repositories, the page itself otherwise); a part without a
// checked page has no link. [Claude Opus 5.5, 2026-12-12]

import SwiftUI

struct ParchmentTerm: Identifiable {
    let label: String
    let url: URL
    var id: String { url.absoluteString }
}

enum ParchmentTerms {

    private static func term(_ label: String, _ url: String) -> ParchmentTerm {
        ParchmentTerm(label: label, url: URL(string: url)!)
    }

    static let steam = term(String(localized: "Steam Subscriber Agreement"), "https://store.steampowered.com/subscriber_agreement/")
    static let wine = term(String(localized: "Wine licence (LGPL 2.1)"), "https://gitlab.winehq.org/wine/wine/-/wikis/Licensing")
    static let dxvk = term(String(localized: "DXVK licence (zlib)"), "https://github.com/doitsujin/dxvk/blob/master/LICENSE")

    /// The links for one tab and list item, in the order shown.
    static func links(tab: ParchmentTab, item: String) -> [ParchmentTerm] {
        switch (tab, item) {
        case (.steam, "steam"), (.steam, "troubleshooting"):
            [steam]
        case (.engines, "crossover"):
            [term(String(localized: "CrossOver End User License Agreement"), "https://www.codeweavers.com/crossover/eula")]
        case (.engines, "highball"):
            [term(String(localized: "Highball engine licence (LGPL 2.1)"), "https://github.com/gauthierpiarrette/highball-engine/blob/main/LICENSE"),
             term(String(localized: "Highball licence (GPL 3.0)"), "https://github.com/gauthierpiarrette/highball/blob/main/LICENSE")]
        case (.engines, "metalsharp"):
            [term(String(localized: "MetalSharp Wine licence (AGPL 3.0)"), "https://github.com/metalsharp/MetalSharp-Wine/blob/main/LICENSE"), wine]
        case (.engines, "whisky"):
            [term(String(localized: "Whisky licence (GPL 3.0)"), "https://github.com/frankea/Whisky/blob/main/LICENSE"), wine,
             term(String(localized: "DXMT licence (LGPL 2.1)"), "https://github.com/3Shain/dxmt/blob/main/LICENSE"), dxvk]
        case (.addons, "x87sidecar"):
            [term(String(localized: "x87sidecar licence (MIT)"), "https://github.com/athei/x87sidecar/blob/master/LICENSE")]
        case (.addons, "moltenvk"):
            [term(String(localized: "MoltenVK licence (Apache 2.0)"), "https://github.com/KhronosGroup/MoltenVK/blob/main/LICENSE")]
        case (.addons, "kosmickrisp"):
            [term(String(localized: "Mesa licence (MIT)"), "https://docs.mesa3d.org/license.html"),
             term(String(localized: "Vulkan loader licence (Apache 2.0)"), "https://github.com/KhronosGroup/Vulkan-Loader/blob/main/LICENSE.txt")]
        case (.addons, "dxvk"):
            [dxvk]
        // MetalStream (frame generation's Streamline stand-in), checked 2026-12-13 [Claude Opus 5.5, 2026-12-13]
        case (.addons, "metalstream"):
            [term(String(localized: "MetalStream licence (MIT)"), "https://github.com/DuolaD/MetalStream/blob/main/LICENSE")]
        case (.addons, "d3dmetal"):
            // Apple publishes no page for D3DMetal's own licence; it ships in the disk image and the import shows
            // it. The download itself is under Apple's developer agreements.
            [term(String(localized: "Apple's developer agreements"), "https://developer.apple.com/support/terms/")]
        case (.prefixes, "prefixes"):
            [term(String(localized: "Winetricks licence (LGPL 2.1)"), "https://github.com/Winetricks/winetricks/blob/master/COPYING")]
        default:
            []
        }
    }
}

// The links under a Details panel: a thin ink rule, then one underlined ink link per line. Flat, no glass.
// Links open in the default browser. [Claude Opus 5.5, 2026-12-12]
struct ParchmentTermsBar: View {
    let terms: [ParchmentTerm]

    var body: some View {
        if !terms.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Rectangle().fill(Parchment.ink).frame(height: 1)
                Text("Terms and licences").font(.system(size: 11, weight: .medium)).tracking(1)
                    .padding(.top, 2)
                ForEach(terms) { term in
                    Link(destination: term.url) {
                        Text(term.label).font(.system(size: 13)).underline()
                    }
                    .foregroundStyle(Parchment.ink)
                    .help(term.url.absoluteString)
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
