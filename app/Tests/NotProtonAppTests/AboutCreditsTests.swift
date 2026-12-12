import Foundation
import Testing

@testable import NotProtonApp

@Suite("About credits")
struct AboutCreditsTests {

    @Test("The About panel credits upstream and disclaims affiliation")
    func creditsNameUpstreamAndDisclaimAffiliation() {
        let text = AboutCredits.text
        #expect(text.contains("fork of NotProton"))
        #expect(text.contains("https://github.com/NotProtonNot/NotProton"))
        #expect(text.contains("not affiliated"))
        #expect(text.contains("Valve"))
        #expect(text.contains("CodeWeavers"))
        #expect(text.contains("Highball"))
        #expect(text.contains("GPLv3"))
        #expect(text.contains("HighballKit"))
        #expect(text.contains("highball-db"))
    }

    // Fails if the icon's credit leaves About: CC BY-SA 4.0 requires the author, the licence and the source.
    // [Claude Opus 5.5, 2026-12-13]
    @Test("The About panel credits the icon's stela drawing with its licence and source")
    func creditsTheIcon() {
        let text = ForkCredits.text
        #expect(text.contains("A. Parrot"))
        #expect(text.contains("CC BY-SA 4.0"))
        #expect(text.contains("https://commons.wikimedia.org/wiki/File:RosettaStoneAsPartOfOriginalStele_revised.svg"))
    }
}
