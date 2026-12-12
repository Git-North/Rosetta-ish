// The warning row for the macOS table (Fork/MacOSSupport.swift): one StatusRow in the item's Details panel,
// in the warning tone, with the table's sources as small print. Shows nothing when the running macOS is inside
// what the sources say. Why a view of its own: engine rows, add-on rows and the Highball licence sheet all
// show it, and the Status view files then take one line each. It never blocks anything. [Claude Sonnet 5.5, 2026-12-13]

import SwiftUI

struct MacOSWarningRow: View {
    let lines: [String]
    let sources: String

    // A pinned build: the warnings of the tools the app lists for it
    init(build: RunnerBuild?, running: MacOSVersion = .running) {
        guard let build else { lines = []; sources = ""; return }
        let tools = MacOSSupport.shownTools(of: build)
        lines = MacOSSupport.lines(for: build, tools: tools, running: running)
        sources = MacOSSupport.sources(for: build, tools: tools)
    }

    // An add-on (its folder name) or "d3dmetal"
    init(key: String, running: MacOSVersion = .running) {
        lines = MacOSSupport.warning(forKey: key, running: running).map { [$0] } ?? []
        sources = MacOSSupport.table[key]?.source ?? ""
    }

    var body: some View {
        if !lines.isEmpty {
            StatusRow(
                title: String(localized: "macOS version"),
                value: lines.joined(separator: "\n"),
                tone: .warning,
                detail: sources.isEmpty ? nil : String(localized: "Source: \(sources)")
            )
        }
    }
}
