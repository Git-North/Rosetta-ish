// The one question compact backups ask, and their messages: on a drive that cannot clone files and with no
// Command Line Tools, a backup first asks whether to install Apple's tools (git snapshots) or to use .tar.xz
// archives. A no is remembered and never asked again. Why ask at all: the user wants git when it can be had,
// and Apple's installer is a click away. Hooks: PrefixesModel.backUp sets the targets, PrefixesView and
// BackupsView show the dialogs. [Claude Opus 5.5, 2026-12-12]

import Observation
import SwiftUI

@MainActor
@Observable
final class CompactBackupQuestion {
    static let shared = CompactBackupQuestion()

    // Prefixes waiting on the answer; empty when nothing is being asked
    var targets: [WinePrefix] = []
    // A line to show once: the installer started, or an extraction failed
    var message: String?
}

struct CompactBackupDialogs: ViewModifier {
    let model: PrefixesModel
    @State private var question = CompactBackupQuestion.shared

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                String(localized: "Install Apple's Command Line Tools for smaller backups?"),
                isPresented: Binding(get: { !question.targets.isEmpty },
                                     set: { if !$0 { question.targets = [] } }),
                titleVisibility: .visible
            ) {
                Button("Install Command Line Tools") {
                    question.targets = []
                    CompactBackup.installTools()
                    question.message = String(localized: "Apple's installer is open. Once it finishes, back up again and Rosetta-ish keeps the backup in git.")
                }
                .keyboardShortcut(.defaultAction)
                Button("Use .tar.xz Archives") {
                    let targets = question.targets
                    question.targets = []
                    CompactBackup.declined = true
                    Task { await model.backUp(targets) }
                }
                Button("Cancel", role: .cancel) { question.targets = [] }
            } message: {
                Text("This drive cannot share data between copies, so a plain backup would take the game's whole prefix every time. With Apple's free Command Line Tools, Rosetta-ish keeps backups in git, which shares unchanged files and compresses them. Without them, each backup is a compressed .tar.xz archive. If you choose archives, Rosetta-ish won't ask again.")
            }
            .alert(
                question.message ?? "",
                isPresented: Binding(get: { question.message != nil },
                                     set: { if !$0 { question.message = nil } })
            ) {
                Button("OK", role: .cancel) { question.message = nil }
            }
    }
}

extension PrefixesModel {
    // A git snapshot is not a folder, so it is made into one beside the prefix first, then shown in Finder.
    // Off the main thread, since a big prefix takes a while to write out. [Claude Opus 5.5, 2026-12-12]
    func revealSnapshot(_ backup: PrefixBackup) {
        let url = backup.url
        Task {
            do {
                let folder = try await Task.detached { try CompactBackup.extract(url) }.value
                PrefixTools.reveal(at: folder)
            } catch {
                CompactBackupQuestion.shared.message = error.localizedDescription
            }
        }
    }
}
