// Where the projects Proton-ish builds on live, linked from the Status screen

import Foundation

enum ProjectLinks {
    static let notProton = URL(string: "https://github.com/NotProtonNot/NotProton")!
    static let highball = URL(string: "https://github.com/gauthierpiarrette/highball")!
    // fork: where new versions appear, for the app menu [Claude Opus 5.6, 2026-12-23]
    static let releases = URL(string: "https://github.com/Git-North/Rosetta-ish/releases")!
    static let crossOver = URL(string: "https://www.codeweavers.com/crossover")!
}
