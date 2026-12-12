// The fork's own credit, shown above upstream's in the About panel. Why separate: upstream's credit
// stays as it is (it is true of Proton-ish), and AboutCredits gets a one-line hook. Worded so
// scripts/fork/rename.py leaves it alone in both directions. [Claude Opus 5.5, 2026-12-11; Whisky sentence added
// by Claude Sonnet 5.5, 2026-12-12; icon credit, which CC BY-SA 4.0 requires, Claude Opus 5.5, 2026-12-13]

enum ForkCredits {
    static var text: String {
        String(localized: """
        Rosetta-ish is a fork of Proton-ish by MagnusPladsen (https://github.com/MagnusPladsen/Proton-ish), \
        released under GPLv3 and not affiliated with or endorsed by MagnusPladsen. It adds two runners that need \
        neither Rosetta 2 nor CrossOver: MetalSharp Wine (AGPL-3.0, https://github.com/metalsharp/MetalSharp-Wine) \
        and AArchX (LGPL-2.1+, https://github.com/mont127/AArchX), both downloaded or installed separately. \
        A third runner uses the Wine of Whisky (GPL-3.0, https://github.com/frankea/Whisky) and needs Rosetta 2; it is \
        downloaded at your request. The app icon is "Reconstruction of the stela of which the Rosetta Stone was \
        originally a part" by A. Parrot (CC BY-SA 4.0, \
        https://commons.wikimedia.org/wiki/File:RosettaStoneAsPartOfOriginalStele_revised.svg), recoloured and \
        with its white background removed; the icon is under the same licence.
        """)
    }
}
