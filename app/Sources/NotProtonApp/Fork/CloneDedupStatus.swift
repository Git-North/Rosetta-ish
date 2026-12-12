// The app side of CloneDedup: which folders it looks in, the locks and checks around a run, and the
// Troubleshooting row that checks and shares identical Wine files. Fork-only; the hook is one line in
// StatusView's troubleshooting part. Why separate from CloneDedup.swift: that file stays free of app types so it
// can be compiled alone to measure a Mac. [Claude Opus 5.5, 2026-12-12]

import SwiftUI

extension CloneDedup {

    static let step = String(localized: "Share identical Wine files")

    /// Keys of the last results, read by the row through @AppStorage. [Claude Opus 5.5, 2026-12-12]
    enum Stored {
        static let estimate = "cloneDedup.estimate"
        static let saved = "cloneDedup.saved"
        static let checkedAt = "cloneDedup.checkedAt"
    }

    /// The folders to look in, in keeper order. Read-only sources first: each CrossOver app and Highball's own
    /// engines, which belong to CodeWeavers and Highball (and may hold the user's own edits), so their files are
    /// only cloned from, never replaced. Then what the app installs or creates: add-ons (the D3DMetal store is the
    /// source of its own clones), runners, the bridge, each Steam library's prefix templates and game prefixes.
    /// CrossOver's own bottles are not looked at: they are CrossOver's. [Claude Opus 5.5, 2026-12-12]
    static func appRoots(
        support: URL = SupportPaths.support,
        runners: URL = SupportPaths.runners,
        highballHome: URL = HighballSource.home(),
        crossOver: [URL] = CrossOverSource.discover().map(\.bundle),
        libraries: [SteamLibrary] = PrefixStore.libraries()
    ) -> [Root] {
        let fm = FileManager.default
        func children(_ folder: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        var roots: [Root] = []
        for app in crossOver where fm.fileExists(atPath: app.path(percentEncoded: false)) {
            roots.append(Root(url: app, label: app.lastPathComponent, writable: false))
        }
        for engine in children(highballHome.appending(path: "engines")) {
            roots.append(Root(url: engine, label: "Highball \(engine.lastPathComponent)", writable: false))
        }
        let addons = support.appending(path: "addons")
        if fm.fileExists(atPath: addons.path(percentEncoded: false)) {
            roots.append(Root(url: addons, label: String(localized: "Add-ons")))
        }
        for runner in children(runners) {
            roots.append(Root(url: runner, label: String(localized: "Engine \(runner.lastPathComponent)")))
        }
        let bridge = support.appending(path: "bridge")
        if fm.fileExists(atPath: bridge.path(percentEncoded: false)) {
            roots.append(Root(url: bridge, label: String(localized: "Steam bridge")))
        }
        for library in libraries {
            let templates = library.compatdata.appending(path: SupportPaths.prefixTemplateFolder)
            if fm.fileExists(atPath: templates.path(percentEncoded: false)) {
                roots.append(Root(url: templates, label: String(localized: "Prefix templates")))
            }
            for prefix in children(library.compatdata) where prefix.lastPathComponent != SupportPaths.prefixTemplateFolder {
                roots.append(Root(url: prefix, label: String(localized: "Prefix \(prefix.lastPathComponent)")))
            }
        }
        return roots
    }

    /// Why a run must stop, or nil: a process running from one of the folders (a game's Wine, a wineserver kept
    /// alive in a runner) or any wineserver at all, since a prefix's server may run from an engine elsewhere.
    /// Read-only roots do not count: nothing in them is replaced.
    /// Same `ps -axww -o comm=` reading as RunnerSetup.isRunning. Unreadable `ps` counts as busy. [Claude Opus 5.5, 2026-12-12]
    static func busyReason(roots: [Root], ps: String = "/bin/ps") -> String? {
        guard let result = try? Shell.run(ps, ["-axww", "-o", "comm="]), result.succeeded else {
            return String(localized: "Could not list running programs.")
        }
        let folders = roots.filter(\.writable).map { folder in
            let path = folder.url.standardizedFileURL.path(percentEncoded: false)
            return path.hasSuffix("/") ? path : path + "/"
        }
        for line in result.stdout.split(separator: "\n") {
            let command = line.trimmingCharacters(in: .whitespaces)
            if (command as NSString).lastPathComponent.hasPrefix("wineserver") || folders.contains(where: command.hasPrefix) {
                return String(localized: "A game or Wine program is running. Close it and try again.")
            }
        }
        return nil
    }

    /// One whole run for the row: takes the installation lock (so no install, repair or uninstall runs at the
    /// same time), refuses while Wine runs, clears leftovers of an interrupted run, scans fresh and, unless
    /// `checkOnly`, shares. Rechecks running programs at most every two seconds while sharing. [Claude Opus 5.5, 2026-12-12]
    static func run(checkOnly: Bool, progress: @escaping @Sendable (String) -> Void) throws -> String {
        let lock = try DeploymentContent.acquireInstallationLock()
        defer { lock.release() }
        let roots = appRoots()
        if let reason = busyReason(roots: roots) { throw StepFailure(step: step, detail: reason) }
        if !checkOnly { removeLeftovers(in: roots) }
        let plan = scan(roots, progress: progress)
        let defaults = UserDefaults.standard
        defaults.set(Double(plan.saving), forKey: Stored.estimate)
        defaults.set(Date().timeIntervalSince1970, forKey: Stored.checkedAt)
        let estimate = plan.saving.formatted(.byteCount(style: .file))
        AppLog.note("clone dedup: \(plan.scannedFiles) files, \(plan.duplicateFiles) duplicates, about \(plan.saving) bytes to save, skipped \(plan.skipped), \(plan.readOnlyLeft) read-only copies left, \(plan.differing) differing twins")
        plan.differingSamples.forEach { AppLog.note("clone dedup: differs, left alone: \($0)") }
        let leftAlone = leftAloneNote(plan)
        if checkOnly || plan.groups.isEmpty {
            return (plan.groups.isEmpty
                ? String(localized: "Nothing to share: identical files are already clones.")
                : String(localized: "About \(estimate) can be freed by sharing \(plan.duplicateFiles) identical files.")) + leftAlone
        }
        let open = openFiles()
        var lastCheck = Date.distantPast
        let outcome = apply(
            plan,
            shouldStop: {
                guard Date().timeIntervalSince(lastCheck) > 2 else { return nil }
                lastCheck = Date()
                return busyReason(roots: roots)
            },
            isOpen: { open.contains(openKey($0)) },
            progress: progress)
        defaults.set(Double(outcome.saving), forKey: Stored.saved)
        defaults.set(Double(max(plan.saving - outcome.saving, 0)), forKey: Stored.estimate)
        AppLog.note("clone dedup: replaced \(outcome.replaced), freed about \(outcome.saving) bytes, left alone \(outcome.leftAlone), failures \(outcome.failures.count), stopped: \(outcome.stoppedBecause ?? "no")")
        outcome.failures.prefix(20).forEach { AppLog.note("clone dedup failure: \($0)") }
        var message = String(localized: "Freed about \(outcome.saving.formatted(.byteCount(style: .file))) by sharing \(outcome.replaced) identical files.") + leftAlone
        if outcome.leftAlone > 0 { message += " " + String(localized: "\(outcome.leftAlone) changed or open files were left alone.") }
        if let reason = outcome.stoppedBecause { message += " " + String(localized: "Stopped early: \(reason)") }
        if !outcome.failures.isEmpty {
            message += " " + String(localized: "\(outcome.failures.count) files could not be shared; the log has the list.")
        }
        return message
    }
}

extension CloneDedup {
    /// What the scan left alone on purpose, for the message: copies inside CrossOver or Highball's engines (never
    /// written to) and same-named files with other bytes (another version or the user's own change). [Claude Opus 5.5, 2026-12-12]
    static func leftAloneNote(_ plan: Plan) -> String {
        var notes: [String] = []
        if plan.readOnlyLeft > 0 {
            notes.append(String(localized: "\(plan.readOnlyLeft) identical copies inside CrossOver or Highball's engines were left as they are; those folders are only read."))
        }
        if plan.differing > 0 {
            notes.append(String(localized: "\(plan.differing) files differ from a same-named file elsewhere (another version, or changed by you) and were left alone; the log lists some."))
        }
        return notes.isEmpty ? "" : " " + notes.joined(separator: " ")
    }

    /// Steps after which the app asks whether to share: anything that downloads, installs, reinstalls or
    /// updates an engine, an add-on or D3DMetal. Called from SystemStatus.perform after a run that succeeded.
    @MainActor
    static func offer(after step: String) {
        let worthIt: Set<String> = [
            RunnerSetup.Phase.cloning.label, HighballInstaller.step, String(localized: "Enable D3DMetal"),
            MetalSharpInstaller.step, WhiskyInstaller.step, D3DMetalStore.step,
        ]
        guard worthIt.contains(step) || ForkAddons.all.contains(where: { $0.step == step }) else { return }
        Prompt.shared.after = step
    }

    /// The pending question, shown as an alert by `Ask` on the main window. Nil when there is nothing to ask.
    @MainActor
    @Observable
    final class Prompt {
        static let shared = Prompt()
        var after: String?
    }

    /// Asks once after an install whether to share identical files now. "Not Now" changes nothing; nothing is
    /// ever shared without this answer or the Share button. [Claude Opus 5.5, 2026-12-12]
    struct Ask: ViewModifier {
        @Environment(SystemStatus.self) private var status
        @State private var prompt = Prompt.shared

        func body(content: Content) -> some View {
            content.alert(
                String(localized: "Share identical Wine files?"),
                isPresented: Binding(get: { prompt.after != nil }, set: { if !$0 { prompt.after = nil } })
            ) {
                Button(String(localized: "Share")) {
                    prompt.after = nil
                    Task { await status.shareIdenticalFiles(checkOnly: false) }
                }
                Button(String(localized: "Not Now"), role: .cancel) { prompt.after = nil }
            } message: {
                Text("\(prompt.after ?? "") finished. Engines, add-ons and prefixes may now hold identical copies of the same files. Sharing makes them APFS clones: one copy on disk, and each file still changes on its own. You can also do this later under Steam → Troubleshooting.")
            }
        }
    }
}

extension SystemStatus {
    // Runs CloneDedup.run off the main actor under perform, which shows the progress line and the outcome.
    // [Claude Opus 5.5, 2026-12-12]
    func shareIdenticalFiles(checkOnly: Bool) async {
        await perform(from: CloneDedup.step) { progress in
            try await Task.detached(priority: .utility) {
                try CloneDedup.run(checkOnly: checkOnly, progress: progress)
            }.value
        }
    }
}

// The Troubleshooting row: the last estimate and what the last run freed, "Check" (reads only) and "Share".
// Hook: StatusView, troubleshooting part, after the components section. [Claude Opus 5.5, 2026-12-12]
struct CloneDedupSection: View {
    @Environment(SystemStatus.self) private var status
    @AppStorage(CloneDedup.Stored.estimate) private var estimate: Double = -1
    @AppStorage(CloneDedup.Stored.saved) private var saved: Double = 0

    var body: some View {
        Section {
            StatusRow(
                title: String(localized: "Share identical Wine files"),
                value: value,
                tone: estimate > 0 ? .info : nil,
                secondaryAction: StatusAction(
                    label: String(localized: "Check"),
                    help: String(localized: "Count the identical files without changing anything."),
                    isEnabled: status.isIdle
                ) { Task { await status.shareIdenticalFiles(checkOnly: true) } },
                action: StatusAction(
                    label: String(localized: "Share"),
                    help: String(localized: "Make identical files in engines, add-ons and prefixes APFS clones of one copy."),
                    isEnabled: status.isIdle
                ) { Task { await status.shareIdenticalFiles(checkOnly: false) } }
            )
        } header: {
            Text("Disk space")
        }
    }

    private var value: String {
        var parts = [String(localized: "Engines, add-ons and prefixes hold many identical Wine files. Sharing makes them APFS clones: one copy on disk, and each file still changes on its own when a game or an update writes to it.")]
        if estimate >= 0 {
            parts.append(estimate > 0
                ? String(localized: "Last check: about \(Int64(estimate).formatted(.byteCount(style: .file))) can be freed.")
                : String(localized: "Last check: nothing left to share."))
        }
        if saved > 0 {
            parts.append(String(localized: "Last run freed about \(Int64(saved).formatted(.byteCount(style: .file)))."))
        }
        return parts.joined(separator: " ")
    }
}
