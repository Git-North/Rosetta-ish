// Where a Highball engine gets its D3DMetal: only from the copy the user imported from Apple. Highball's
// engine download is installed without D3DMetal (HighballEnvCore/D3DMetalFilter.swift), so this file does
// the rest: it records Apple's licence on an engine once the user's own import goes into it, and the
// download sheet and menu no longer offer to accept a licence for a copy that is not there.
// Why the import accepts: the import window shows Apple's licence from the disk image and asks for the
// user's yes before it copies anything, so that yes is the acceptance. [Claude Sonnet 5.5, 2026-12-23]

import Foundation

enum HighballD3DMetal {

    /// Records Apple's licence on one engine. A parameter of `share`, so a test can replace it.
    typealias Accept = (HighballEngine) throws -> Void

    /// The bundled helper's `accept` command, which writes the licence id into the engine's manifest the
    /// way Highball itself does. [Claude Sonnet 5.5, 2026-12-23]
    /// `helper` is replaced in tests, which must not touch a real engine. [Claude Opus 5.6, 2026-12-23]
    static func acceptWithHelper(_ engine: HighballEngine, helper: URL? = nil) throws {
        let helper = try helper ?? InstallPayload.locate().highballEnv
        let result = try Shell.run(helper.path(percentEncoded: false), ["accept", "--engine", engine.id])
        guard result.succeeded else {
            let detail = result.stderr.isEmpty ? result.stdout : result.stderr
            throw StepFailure(step: String(localized: "Record Apple's licence"),
                              detail: detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// `share` for every usable engine, then the options panel's renderer list is written again. One sentence per
    /// engine for the Status screen. Every way an import reaches an engine ends here: an import, a switch of the
    /// version in use, an engine set up later. Why the list always and not only when a licence is recorded: a new
    /// engine carries the licence over from another one, and RunnerSetup writes the list before the copy is in, so
    /// the panel missed D3DMetal; and a copy that is taken away must leave the list. [Claude Opus 5.6, 2026-12-23]
    static func shareAll(_ engines: [HighballEngine], store: URL = D3DMetalStore.folder, library: URL = D3DMetalStore.library,
                         accept: Accept = { try acceptWithHelper($0) },
                         refresh: () throws -> Void = { try RendererList.sync() }) -> [String] {
        let usable = engines.filter(\.isUsable)
        guard !usable.isEmpty else { return [] }
        // An import by an app version without the library is in `store` only, and engines take theirs from the library
        do { try D3DMetalStore.keepInLibrary(store: store, library: library) } catch { AppLog.note("D3DMetal not kept: \(error)") }
        let notes = usable.map { engine -> String in
            do {
                if let why = try share(engine, library: library, accept: accept) { return "\(engine.displayName): \(why)" }
                let version = D3DMetalStore.versionUsed(byEngine: engine.directory) ?? ""
                return String(localized: "\(engine.displayName) uses D3DMetal \(version), imported from Apple.")
            } catch { return "\(engine.displayName): \(error.localizedDescription)" }
        }
        do { try refresh() } catch { AppLog.note("renderer list not written: \(error)") }
        return notes
    }

    /// Puts the imported copy into `engine` and, when it went in, records the licence the user accepted in
    /// the import window. Returns why nothing was done, or nil. Order matters: the copy goes first, because
    /// the licence is what makes an engine serve D3DMetal, and an engine must never serve one that is not the
    /// user's own import, so a copy of the wrong major version leaves the engine unaccepted. A copy staged
    /// before the licence is recorded is unused (Highball hides D3DMetal until then). [Claude Sonnet 5.5, 2026-12-23]
    static func share(_ engine: HighballEngine, library: URL = D3DMetalStore.library,
                      accept: Accept = { try acceptWithHelper($0) }) throws -> String? {
        if let why = try D3DMetalStore.stageHighball(engineDirectory: engine.directory, library: library) { return why }
        if !engine.d3dmetalAccepted { try accept(engine) }
        return nil
    }

    /// The menu item that accepted Apple's licence for the engine's own copy. Hidden: the engine has none, and
    /// an older engine's own copy is not to be switched on from here. [Claude Sonnet 5.5, 2026-12-23]
    static let offersEnable = false
}
