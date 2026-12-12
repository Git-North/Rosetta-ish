// Lets the Parchment layout show one part of upstream's Status screen at a time (the Steam rows, one engine,
// one add-on) by filtering StatusView's own sections. Why a filter rather than copies of those sections: the
// rows, actions and dialogs stay upstream's, so upstream fixes keep arriving here. [Claude Opus 5.5, 2026-12-12]

import SwiftUI

enum StatusPart: Hashable {
    case all
    case steam, troubleshooting, about
    case crossOver, highball, metalSharp, whisky
    // An add-on's folder name, or "d3dmetal"
    case addon(String)

    func includes(_ other: StatusPart) -> Bool { self == .all || self == other }

    var includesAddons: Bool {
        if case .addon = self { return true }
        return self == .all
    }

    var addon: String? {
        if case .addon(let folder) = self { return folder }
        return nil
    }
}

// StatusView's outer list: upstream's grouped Form for the whole screen, or a plain scrolling column of paper
// rows for one part. Why not the Form for parts: a grouped Form draws its own rounded section boxes, which
// the flat Parchment look can't restyle. [Claude Opus 5.5, 2026-12-12]
struct StatusContainer<Content: View>: View {
    let part: StatusPart
    @ViewBuilder let content: Content

    var body: some View {
        if part == .all {
            Form { content }.formStyle(.grouped)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) { content }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(StatusButtonStyle())
            .toggleStyle(StatusToggleStyle())
        }
    }
}
