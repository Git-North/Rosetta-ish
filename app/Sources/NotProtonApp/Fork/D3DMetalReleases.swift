// Older Game Porting Toolkit releases for the version question that "Get D3DMetal from Apple…" asks first: a fixed list of Apple's own download
// links. Why fixed: the page is read for nothing but the download it offers, so the list cannot come from the
// signed-in page. Why older ones at all: a Highball engine takes an imported D3DMetal only at its own major version
// (3.x now), so someone on a newer toolkit needs an easy way to get a 3.x one.
// Every link is checked against public references, never guessed. Apple's server answers the same for real and
// made-up paths without a sign-in (a redirect to /unauthorized/), so the links cannot be tested unsigned.
// Sources: MacPorts' d3dmetal port (maintained by Gcenx), whose history pins each path with a checksum; for 1.1 also
// ohaiibuzzle/HarborBuilder's build workflow. Left out: 4.x (public code names the files, but only one repository
// gives a full path, for a beta) and 1.0 and the 1.x betas (one blog post each). Apple's page shows the newest by
// default. Not tested: whether Apple still serves each file today. [Claude Opus 5.5, 2026-12-12]

import Foundation

struct D3DMetalRelease: Identifiable, Equatable, Sendable {
    let version: String
    let url: URL
    var id: String { version }

    // A link from the list below, which are constants [Claude Opus 5.5, 2026-12-12]
    init(_ version: String, _ path: String) {
        self.version = version
        url = URL(string: "https://download.developer.apple.com/Developer_Tools/\(path)")!
    }
}

enum D3DMetalReleases {
    // Newest first. 2.0 to 3.0 are the smaller inner "Evaluation environment" images, as MacPorts fetches them;
    // the importer opens those and the full toolkit image alike. 2.0 and 2.1 really sit in Apple's 1.1 folder.
    // Sources per entry: MacPorts commits 198e18f (3.0), d26a25a (2.1), c9e43c3 (2.0), cf41ed0 (1.1). [Claude Opus 5.5, 2026-12-12]
    static let all: [D3DMetalRelease] = [
        D3DMetalRelease("3.0", "Game_Porting_Toolkit_3.0/Evaluation_environment_for_Windows_games_3.0.dmg"),
        D3DMetalRelease("2.1", "Game_Porting_Toolkit_1.1/Evaluation_environment_for_Windows_games_2.1.dmg"),
        D3DMetalRelease("2.0", "Game_Porting_Toolkit_1.1/Evaluation_environment_for_Windows_games_2.0.dmg"),
        D3DMetalRelease("1.1", "Game_Porting_Toolkit_1.1/Game_Porting_Toolkit_1.1.dmg"),
    ]

    // Highball engine releases ship D3DMetal 3.0, so 3 is the answer before any engine is installed
    // [Claude Opus 5.5, 2026-12-12]
    static let highballDefaultMajor = 3

    // The major versions Highball engines here would take: each installed engine's own D3DMetal, or the default
    // when there is none yet. Why from the engines: that is what stageHighball compares with. [Claude Opus 5.5, 2026-12-12]
    static func highballMajors(engines: [HighballEngine] = HighballSource.discover()) -> Set<Int> {
        let own = engines.compactMap { engine in
            D3DMetalStore.frameworkVersion(inExternal: engine.directory.appending(path: "frameworks/renderer/d3dmetal/external"))
                .flatMap(D3DMetalStore.major(of:))
        }
        return own.isEmpty ? [highballDefaultMajor] : Set(own)
    }

    static func matchesHighball(_ release: D3DMetalRelease, majors: Set<Int>) -> Bool {
        D3DMetalStore.major(of: release.version).map(majors.contains) ?? false
    }

    static func label(_ release: D3DMetalRelease, majors: Set<Int>) -> String {
        matchesHighball(release, majors: majors)
            ? String(localized: "D3DMetal \(release.version) (matches Highball)")
            : String(localized: "D3DMetal \(release.version)")
    }

    // Apple sends a direct link to /unauthorized/ when nobody is signed in. Only the address is looked at, not
    // the page. [Claude Opus 5.5, 2026-12-12]
    static func isSignInRedirect(_ url: URL?) -> Bool {
        guard let url, url.host()?.hasSuffix("apple.com") == true else { return false }
        return url.path().hasPrefix("/unauthorized")
    }
}
