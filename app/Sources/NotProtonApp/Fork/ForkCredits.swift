// The fork's own credit, shown above upstream's in the About panel. Why separate: upstream's credit
// stays as it is (it is true of Proton-ish), and AboutCredits gets a one-line hook. Worded so
// scripts/fork/rename.py leaves it alone in both directions ("Rosetta-ish is a fork of", "/Rosetta-ish" in links,
// "the fork" elsewhere). Lists every runner and add-on the fork sets up, with its licence, and says Claude Code
// helps write the fork. [Claude Opus 5.5, 2026-12-11; Whisky sentence added by Claude Sonnet 5.5, 2026-12-12;
// icon credit, which CC BY-SA 4.0 requires, Claude Opus 5.5, 2026-12-13; rewritten for the fork's later parts by
// Claude Opus 5.5, 2026-12-13]

enum ForkCredits {
    static var text: String {
        String(localized: """
        Rosetta-ish is a fork of Proton-ish by MagnusPladsen (https://github.com/MagnusPladsen/Proton-ish), \
        made by Git-North (https://github.com/Git-North/Rosetta-ish), released under GPLv3 and not affiliated with or \
        endorsed by MagnusPladsen. The fork's own changes are written with the help of Claude Code, Anthropic's AI \
        coding tool.

        Runners the fork adds: MetalSharp Wine (AGPL-3.0, https://github.com/metalsharp/MetalSharp-Wine), AArchX \
        (LGPL-2.1+, https://github.com/mont127/AArchX), and the Wine of Whisky (GPL-3.0, https://github.com/frankea/Whisky) \
        with DXMT (LGPL-2.1, https://github.com/3Shain/dxmt) and DXVK (zlib, https://github.com/doitsujin/dxvk), each \
        downloaded or installed separately at your request. With a CrossOver that ships it, Apple's CrossArchitecture \
        translator is used in place from your own CrossOver, under the CrossOver EULA.

        Add-ons the fork can set up at your request: x87sidecar (MIT, https://github.com/athei/x87sidecar), MoltenVK \
        (Apache-2.0, https://github.com/KhronosGroup/MoltenVK), KosmicKrisp from Mesa (MIT, https://mesa3d.org) with the \
        Vulkan loader (Apache-2.0, https://github.com/KhronosGroup/Vulkan-Loader), DXVK (zlib) and MetalStream (MIT, \
        https://github.com/DuolaD/MetalStream). D3DMetal can be imported from Apple's Game Porting Toolkit, which you \
        download from Apple under Apple's terms. None of these projects is affiliated with or endorses the fork.

        The app icon is "Reconstruction of the stela of which the Rosetta Stone was originally a part" by A. Parrot \
        (CC BY-SA 4.0, https://commons.wikimedia.org/wiki/File:RosettaStoneAsPartOfOriginalStele_revised.svg), \
        recoloured and with its white background removed; the icon is under the same licence.
        """)
    }
}
