// Prefixes that link Wine's program files to a locked master on drives that cannot clone (made by
// compat_run.sh, "linked prefixes"). This file reads those links for backups and turns a linked prefix back
// into one that holds its own files. Why here and not upstream: the links are this fork's, and upstream's
// files get one-line hooks only. [Claude Opus 5.5, 2026-12-12]

import Darwin
import Foundation

enum LinkedPrefix {

    static let markerName = ".rosetta-ish-master"
    static let mastersFolder = "notproton-template/masters"
    static let sharedStoreFolder = "notproton-template/backups.git"

    // One link from a prefix into a master: its path inside the prefix and the master file it reads.
    struct Link: Equatable {
        let relative: String
        let target: URL
    }

    // The master a prefix (or an old copy of one) links to, from the marker compat_run.sh writes.
    static func masterID(of folder: URL) -> String? {
        guard let text = try? String(contentsOf: folder.appending(path: markerName), encoding: .utf8) else { return nil }
        let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    static func isLinked(_ prefix: WinePrefix) -> Bool { masterID(of: prefix.pfx) != nil }

    // Shared object store for git snapshots of every game in this library, beside the masters.
    static func sharedStore(for prefix: WinePrefix) -> URL {
        prefix.library.compatdata.appending(path: sharedStoreFolder)
    }

    // Every link under drive_c that points into a master, found by the link text. Why the text and not a
    // marker list: links made by any runner version, or left by a cut-short relink, are all found the same
    // way. [Claude Opus 5.5, 2026-12-12]
    static func links(in folder: URL) -> [Link] {
        let fm = FileManager.default
        let rootPath = folder.path(percentEncoded: false)
        guard let walker = fm.enumerator(atPath: (rootPath as NSString).appendingPathComponent("drive_c")) else { return [] }
        var found: [Link] = []
        while let inner = walker.nextObject() as? String {
            guard walker.fileAttributes?[.type] as? FileAttributeType == .typeSymbolicLink else { continue }
            let relative = "drive_c/" + inner
            let path = (rootPath as NSString).appendingPathComponent(relative)
            guard let text = try? fm.destinationOfSymbolicLink(atPath: path),
                  text.contains("notproton-template/masters/") else { continue }
            let base = (path as NSString).deletingLastPathComponent
            let target = text.hasPrefix("/") ? text : (base as NSString).appendingPathComponent(text)
            found.append(Link(relative: relative, target: URL(filePath: (target as NSString).standardizingPath)))
        }
        return found.sorted { $0.relative < $1.relative }
    }

    // Replaces each link with a private copy of the file, then drops the marker so launches stop relinking
    // it. Each copy is written beside the link and renamed over it, so a cut-short run leaves every file
    // readable. The copy's flags are cleared because the master's lock would come along. Refused while the
    // game runs. [Claude Opus 5.5, 2026-12-12]
    @discardableResult
    static func makeIndependent(_ prefix: WinePrefix) throws -> Int {
        guard let claim = PrefixStore.claim(prefix) else {
            throw StepFailure(
                step: String(localized: "Make independent"),
                detail: String(localized: "\(prefix.title) is running. Quit the game first."))
        }
        defer { claim.release() }
        let fm = FileManager.default
        var copied = 0
        for link in links(in: prefix.pfx) {
            let at = prefix.pfx.appending(path: link.relative)
            guard fm.fileExists(atPath: link.target.path(percentEncoded: false)) else {
                // A link to a master that is gone reads nothing; Wine puts its own file back on the next launch.
                try fm.removeItem(at: at)
                continue
            }
            let staged = at.deletingLastPathComponent().appending(path: ".\(at.lastPathComponent).np-own.\(getpid())")
            try? fm.removeItem(at: staged)
            try fm.copyItem(at: link.target, to: staged)
            guard chflags(staged.path(percentEncoded: false), 0) == 0,
                  rename(staged.path(percentEncoded: false), at.path(percentEncoded: false)) == 0 else {
                let code = errno
                try? fm.removeItem(at: staged)
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            copied += 1
        }
        try fm.removeItem(at: prefix.pfx.appending(path: markerName))
        return copied
    }

    // Sentence for the Prefixes page after the action.
    static func outcome(_ done: [WinePrefix]) -> String? {
        guard let first = done.first else { return nil }
        guard done.count == 1 else { return String(localized: "\(done.count) prefixes now hold their own files.") }
        return String(localized: "The prefix for \(first.title) now holds its own files.")
    }
}
