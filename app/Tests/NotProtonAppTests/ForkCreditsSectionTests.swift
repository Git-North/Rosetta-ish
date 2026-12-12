// Tests for the fork's credit on the About part. If these fail: a paragraph of the credit goes missing, or a URL
// in it is no longer a link, or a link swallows the bracket or full stop after it. [Claude Opus 5.5, 2026-12-13]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("Fork credit section")
struct ForkCreditsSectionTests {

    @Test("The credit splits into its paragraphs and every URL in it becomes a link")
    func linksEveryURL() {
        let paragraphs = ForkCreditsSection.paragraphs(ForkCredits.text)
        #expect(!paragraphs.isEmpty)
        let urls = paragraphs.flatMap { paragraph in
            ForkCreditsSection.linked(paragraph).runs.compactMap(\.link)
        }
        let written = ForkCredits.text.components(separatedBy: .whitespacesAndNewlines).filter { $0.contains("https://") }
        #expect(urls.count == written.count, "\(urls)")
        #expect(urls.allSatisfy { $0.scheme == "https" })
    }

    @Test("A link stops before the closing bracket and full stop")
    func linkBounds() {
        let text = ForkCreditsSection.linked("Whisky (GPL-3.0, https://github.com/frankea/Whisky).")
        let linked = text.runs.filter { $0.link != nil }.map { String(text[$0.range].characters) }
        #expect(linked == ["https://github.com/frankea/Whisky"])
    }
}
