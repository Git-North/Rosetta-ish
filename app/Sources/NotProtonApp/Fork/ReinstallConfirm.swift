// The question every Reinstall button asks before it does anything: what happens, how big a download it is
// (if any), and that games and saves stay. Why a file of its own: StatusView and the fork's sections get one
// hook each (a gate, a modifier and an ask), and the texts and the "nothing starts before Yes" rule stay
// testable without SwiftUI. [Claude Sonnet 5.5, 2026-12-23]

import SwiftUI

/// One question's words. Plain strings, so a test can read them. [Claude Sonnet 5.5, 2026-12-23]
struct ReinstallPrompt: Equatable {
    let title: String
    let message: String
    let button: String
}

/// The words for each Reinstall. Each one says what the button really does, checked against the code that
/// runs: Rosetta-ish into Steam and the Highball and CrossOver rows copy files that are already on this Mac
/// (SteamInstaller, RunnerInstaller.clone from an engine or an install); only MetalSharp and Whisky download
/// (downloadMetalSharp, downloadWhisky). Every case replaces nothing but Rosetta-ish's own copy: game
/// prefixes live in Steam's compatdata and the saves in the game's own folders, and none of these steps
/// touches them. Add-ons have no Reinstall button (only Download and Update), so they are not here.
/// [Claude Sonnet 5.5, 2026-12-23]
enum ReinstallText {
    // Shared tail. Why a function and not a constant: String(localized:) must see a literal to extract it.
    private static var staysLine: String { String(localized: "Your games and saves stay.") }

    static func rosettaish() -> ReinstallPrompt {
        ReinstallPrompt(
            title: String(localized: "Reinstall Rosetta-ish into Steam?"),
            message: String(localized: "It already looks installed. This puts the files from this app back into Steam, and closes Steam first if any of them need replacing. Nothing is downloaded.")
                + " " + staysLine,
            button: String(localized: "Reinstall"))
    }

    static func highball(name: String) -> ReinstallPrompt {
        ReinstallPrompt(
            title: String(localized: "Reinstall \(name)?"),
            message: String(localized: "This copies the engine again from Highball's folder on this Mac and replaces Rosetta-ish's copy. Nothing is downloaded.")
                + " " + staysLine,
            button: String(localized: "Reinstall"))
    }

    static func crossOver(name: String) -> ReinstallPrompt {
        ReinstallPrompt(
            title: String(localized: "Reinstall \(name)?"),
            message: String(localized: "This copies CrossOver again from its app on this Mac and replaces Rosetta-ish's copy. Nothing is downloaded.")
                + " " + staysLine,
            button: String(localized: "Reinstall"))
    }

    /// The two pinned downloads, so the views pass a version only and a test can read the words.
    /// [Claude Sonnet 5.5, 2026-12-23]
    static func metalSharp(version: String) -> ReinstallPrompt {
        download(name: String(localized: "MetalSharp Wine \(version)"),
                 bytes: MetalSharpInstaller.release.bytes, needs: MetalSharpInstaller.diskNeeded)
    }

    static func whisky(version: String) -> ReinstallPrompt {
        download(name: String(localized: "Whisky Wine \(version)"),
                 bytes: WhiskyInstaller.release.bytes, needs: WhiskyInstaller.diskNeeded)
    }

    /// `bytes` is the pinned release's size, `needs` the free space the unpacking asks for (the same number
    /// the installer checks before it starts).
    static func download(name: String, bytes: Int64, needs: Int64) -> ReinstallPrompt {
        let size = bytes.formatted(.byteCount(style: .file))
        let space = needs.formatted(.byteCount(style: .file))
        return ReinstallPrompt(
            title: String(localized: "Reinstall \(name)?"),
            message: String(localized: "This downloads \(name) from GitHub (\(size)) again and replaces Rosetta-ish's copy. It needs about \(space) of free space while it unpacks.")
                + " " + staysLine,
            button: String(localized: "Download and Reinstall"))
    }
}

/// Holds the one pending question. `ask` only remembers the action; nothing runs until `confirm`. Why this
/// shape: the rule "nothing starts before the user says yes" is then one object a test can drive without a
/// window. [Claude Sonnet 5.5, 2026-12-23]
@MainActor @Observable
final class ReinstallGate {
    struct Request: Identifiable {
        let id = UUID()
        let prompt: ReinstallPrompt
        let start: @MainActor () -> Void
    }

    private(set) var pending: Request?
    private var started: UUID?

    func ask(_ prompt: ReinstallPrompt, start: @escaping @MainActor () -> Void) {
        pending = Request(prompt: prompt, start: start)
    }

    func confirm() {
        if let request = pending { confirm(request) }
    }

    /// Starts the question the user answered, once: a second click on Yes does nothing. Why it takes the request
    /// and not `pending`: SwiftUI may close the alert, which clears `pending`, before the button's action runs.
    /// [Claude Opus 5.6, 2026-12-23]
    func confirm(_ request: Request) {
        guard started != request.id else { return }
        started = request.id
        if pending?.id == request.id { pending = nil }
        request.start()
    }

    func cancel() { pending = nil }

    /// The one entry every button goes through: a Reinstall (`asks`) opens the question and starts nothing; the
    /// first Set Up, Download or Repair starts at once as before. `prompt` is built only when it is asked. Why
    /// here and not in each view's closure: the choice is the rule the tests guard. [Claude Sonnet 5.5, 2026-12-23]
    func press(asks: Bool, prompt: @autoclosure () -> ReinstallPrompt, start: @escaping @MainActor () -> Void) {
        if asks { ask(prompt(), start: start) } else { start() }
    }

    /// A status row's button that goes through `press`. Why: the views then hold one call instead of a closure
    /// that decides. [Claude Sonnet 5.5, 2026-12-23]
    func action(label: String, isProminent: Bool = false, help: String? = nil, isEnabled: Bool, asks: Bool,
                prompt: @escaping () -> ReinstallPrompt, start: @escaping @MainActor () -> Void) -> StatusAction {
        StatusAction(label: label, isProminent: isProminent, help: help, isEnabled: isEnabled) { [self] in
            press(asks: asks, prompt: prompt(), start: start)
        }
    }
}

extension SystemStatus {
    /// Whether an install would only repeat a complete one; the same test as the row that shows "Installed".
    /// [Claude Opus 5.6, 2026-12-23]
    var installRepeats: Bool {
        guard let snapshot, case .installed = snapshot.steam else { return false }
        return snapshot.payload.isSteamComplete
    }

    /// The Setup menu's Install (Cmd-I): asks like the Reinstall button when Rosetta-ish is already installed. Why:
    /// the menu item is always there, so it went around the question. [Claude Opus 5.6, 2026-12-23]
    func requestInstall(asking gate: ReinstallGate) {
        guard canInstall else { return }
        gate.press(asks: installRepeats, prompt: ReinstallText.rosettaish()) { Task { await self.requestInstall() } }
    }
}

extension View {
    /// Shows the gate's question as a sheet-style alert. Cancel carries Return and the Reinstall button has no
    /// shortcut, so a stray Return cannot start a download. Whether Escape still cancels too is not known: the
    /// Return shortcut may take its place. Why .alert and not .confirmationDialog: the message stays visible and
    /// Cancel can be the default. Put it on one row or a whole screen, not on a Section, which may repeat it for
    /// every row. Untested on screen, by the no-sound rule of the night it was written. [Claude Opus 5.6, 2026-12-23]
    func reinstallConfirmation(_ gate: ReinstallGate) -> some View {
        alert(
            gate.pending?.prompt.title ?? "",
            isPresented: Binding(
                get: { gate.pending != nil },
                // However the alert closes, the question is gone. Why: one left behind would keep this true, and the
                // next question would never show. The Reinstall button brings its own request, so it still starts.
                // [Claude Opus 5.6, 2026-12-23]
                set: { if !$0 { gate.cancel() } }
            ),
            presenting: gate.pending
        ) { request in
            Button(String(localized: "Cancel"), role: .cancel) { gate.cancel() }
                .keyboardShortcut(.defaultAction)
            Button(request.prompt.button) { gate.confirm(request) }
        } message: { request in
            Text(request.prompt.message)
        }
    }
}
