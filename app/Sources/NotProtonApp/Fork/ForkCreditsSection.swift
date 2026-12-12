// The fork's credit on the Status screen's About part, above upstream's "Thanks", which stays as it is. Same text
// as the About panel (ForkCredits.text), one paragraph per block, with every URL in it a link that opens in the
// browser, as the Thanks section's links do. Why: the About tab showed only upstream's thanks and nothing about
// the fork; the user asked to "fix the credits too". Hook: one line in Views/StatusView.swift.
// [Claude Opus 5.5, 2026-12-13]

import Foundation
import SwiftUI

struct ForkCreditsSection: View {
    var body: some View {
        Section("Rosetta-ish") {
            ForEach(Array(Self.paragraphs(ForkCredits.text).enumerated()), id: \.offset) { _, paragraph in
                Text(Self.linked(paragraph))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    // Nonisolated: plain string work, which the view's main-actor isolation would otherwise force onto the main
    // thread, and the tests call them from elsewhere (they trapped). [Claude Opus 5.5, 2026-12-13]
    /// The credit's paragraphs, split at blank lines.
    nonisolated static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// The paragraph with each http(s) URL made a link, underlined. A URL's closing bracket or full stop stays text.
    nonisolated static func linked(_ paragraph: String) -> AttributedString {
        var result = AttributedString(paragraph)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return result }
        let whole = NSRange(paragraph.startIndex..., in: paragraph)
        for match in detector.matches(in: paragraph, range: whole) {
            guard let url = match.url, ["http", "https"].contains(url.scheme ?? ""),
                  let range = Range(match.range, in: paragraph) else { continue }
            // By character offset: a String's index is not valid in the AttributedString made from it
            let start = paragraph.distance(from: paragraph.startIndex, to: range.lowerBound)
            let length = paragraph.distance(from: range.lowerBound, to: range.upperBound)
            let lower = result.characters.index(result.startIndex, offsetBy: start)
            let upper = result.characters.index(lower, offsetBy: length)
            result[lower..<upper].link = url
            result[lower..<upper].underlineStyle = .single
        }
        return result
    }
}
