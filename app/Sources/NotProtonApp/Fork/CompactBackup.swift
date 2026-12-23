// Prefix backups on drives that cannot clone files (HFS+, exFAT and the like): snapshots in a git store beside
// the prefix when Apple's Command Line Tools are installed, otherwise a .tar.xz archive. APFS drives keep
// upstream's copy, which is a clone there and costs almost nothing. Why: on other drives that copy costs the
// prefix's full size every time; git shares unchanged files between snapshots and compresses them, and tar.xz
// needs nothing beyond macOS. Hooks, one line each: PrefixTools.backUp, PrefixStore.backupDetails,
// PrefixTools.deleteBackup, PrefixesModel.backUp and .reveal, PrefixesView. [Claude Opus 5.5, 2026-12-12]

import Foundation

enum CompactBackup {

    enum Method: Equatable, Sendable {
        case clone
        case git(URL)
        case archive
    }

    // What a backup on this drive should do; askAboutTools means nobody has said yes or no to the tools yet.
    enum Plan: Equatable, Sendable {
        case clone
        case git(URL)
        case askAboutTools
        case archive
    }

    static let repoName = "pfx.backups.git"
    static let archiveSuffix = ".tar.xz"
    static let emptyDirsName = ".rosetta-ish-empty-dirs"
    static let extractedPrefix = "pfx.extracted"
    static let declinedKey = "CompactBackupDeclinedCommandLineTools"

    // Pure choice, kept apart from the live checks so tests can walk every branch. [Claude Opus 5.5, 2026-12-12]
    static func plan(clones: Bool, git: URL?, declined: Bool) -> Plan {
        if clones { return .clone }
        if let git { return .git(git) }
        return declined ? .archive : .askAboutTools
    }

    // Looks for git only off APFS. Why: an APFS backup should not start a process it will never use.
    static func plan(for prefix: WinePrefix) -> Plan {
        if supportsClones(prefix.root) { return .clone }
        return plan(clones: false, git: gitTool(), declined: declined)
    }

    static func supportsClones(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning ?? false
    }

    // Git from the active developer folder, found without running /usr/bin/git. Why: that path is a stub that
    // opens Apple's "install developer tools" dialog on a Mac without them. xcode-select -p only prints or
    // fails. [Claude Opus 5.5, 2026-12-12]
    static func gitTool() -> URL? {
        guard let result = try? Shell.run("/usr/bin/xcode-select", ["-p"]), result.succeeded else { return nil }
        let folder = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folder.isEmpty else { return nil }
        let git = URL(filePath: folder).appending(path: "usr/bin/git")
        return FileManager.default.isExecutableFile(atPath: git.path(percentEncoded: false)) ? git : nil
    }

    static var declined: Bool {
        get { UserDefaults.standard.bool(forKey: declinedKey) }
        set { UserDefaults.standard.set(newValue, forKey: declinedKey) }
    }

    // True when a backup of any target would need the yes-or-no about Apple's tools first.
    static func asksAboutTools(_ targets: [WinePrefix]) -> Bool {
        targets.contains { plan(for: $0) == .askAboutTools }
    }

    // MARK: Making a backup

    // Hook for PrefixTools.backUp: nil leaves the clone copy to upstream. A prefix nobody has asked about yet
    // gets an archive, so a backup started outside the Prefixes page never waits on a question.
    // [Claude Opus 5.5, 2026-12-12]
    static func backUp(_ prefix: WinePrefix, now: Date, method: Method? = nil) throws -> URL? {
        let chosen: Method
        if let method {
            chosen = method
        } else {
            switch plan(for: prefix) {
            case .clone: return nil
            case .git(let git): chosen = .git(git)
            case .askAboutTools, .archive: chosen = .archive
            }
        }
        switch chosen {
        case .clone: return nil
        case .git(let git):
            return try holdsGitFolder(prefix.pfx) ? archive(prefix, now: now) : snapshot(prefix, now: now, git: git)
        case .archive: return try archive(prefix, now: now)
        }
    }

    static func stamp(_ now: Date) -> String {
        "\(PrefixStore.backupPrefix)-\(PrefixStore.backupClock().string(from: now))"
    }

    // A unique name, -2, -3 and on when two backups land in the same second. Same rule as upstream's slots.
    static func uniqueName(_ base: String, taken: (String) -> Bool) -> String {
        var name = base
        var next = 2
        while taken(name) {
            name = "\(base)-\(next)"
            next += 1
        }
        return name
    }

    // What a .tar.xz of a linked prefix does with its links, from the two boxes on the Backups page. Following
    // wins over bundling, since an archive of real files needs no master. [Claude Opus 5.5, 2026-12-13]
    enum ArchiveLinks: Equatable, Sendable {
        case keep          // links only; a note keeps the master
        case bundleMaster  // the master folder goes in the same archive, links point at it
        case follow        // the master's files are stored in place of the links
    }

    static let bundleMasterKey = "CompactBackupArchiveBundlesMaster"
    static let followLinksKey = "CompactBackupArchiveFollowsLinks"

    static var archiveLinks: ArchiveLinks {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: followLinksKey) { return .follow }
        return defaults.bool(forKey: bundleMasterKey) ? .bundleMaster : .keep
    }

    static func archive(_ prefix: WinePrefix, now: Date, links: ArchiveLinks = archiveLinks) throws -> URL {
        let fm = FileManager.default
        let name = uniqueName(stamp(now)) {
            fm.fileExists(atPath: prefix.root.appending(path: $0 + archiveSuffix).path(percentEncoded: false))
        }
        let destination = prefix.root.appending(path: name + archiveSuffix)
        // Written under a partial name and renamed at the end. Why: a failed or cut-short archive must not
        // show up as a backup.
        let partial = prefix.root.appending(path: ".\(name).partial")
        defer { try? fm.removeItem(at: partial) }
        // A linked prefix's archive keeps only the links, so a note beside it names the master it needs and
        // the launcher's cleanup keeps that master. Written first, so no archive is ever without it.
        // [Claude Opus 5.5, 2026-12-12]
        let note = masterNote(for: destination)
        let scratch = fm.temporaryDirectory.appending(path: "rosetta-ish-archive-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: scratch) }
        let contents = try archiveContents(prefix, links: links, scratch: scratch)
        if contents.needsMaster, let master = LinkedPrefix.masterID(of: prefix.pfx) {
            try Data((master + "\n").utf8).write(to: note)
        }
        do {
            try compress(tarArguments: contents.arguments, into: partial)
            try fm.moveItem(at: partial, to: destination)
        } catch {
            try? fm.removeItem(at: note)
            throw error
        }
        return destination
    }

    // The tar arguments for each way of handling links, and whether the result still needs the live master.
    // Bundling: the prefix and its master are taken from compatdata and renamed to pfx/ and master/, and
    // tar's -s also rewrites each link (one ../ fewer, master/ in place of the masters path), so the archive
    // unpacks anywhere with working links. Following: the links are left out by anchored exclude patterns and
    // the master's files go in under the same names through an mtree list (contents=). Why not tar -L: that
    // follows every link, and dosdevices/z: points at /. [Claude Opus 5.5, 2026-12-13]
    static func archiveContents(_ prefix: WinePrefix, links mode: ArchiveLinks, scratch: URL)
        throws -> (arguments: [String], needsMaster: Bool) {
        let fm = FileManager.default
        let plain = (["-C", prefix.root.path(percentEncoded: false), "pfx"], LinkedPrefix.isLinked(prefix))
        guard mode != .keep, let id = LinkedPrefix.masterID(of: prefix.pfx) else { return plain }
        switch mode {
        case .keep:
            return plain
        case .bundleMaster:
            let compat = prefix.library.compatdata
            let master = "\(LinkedPrefix.mastersFolder)/\(id)"
            guard fm.fileExists(atPath: compat.appending(path: master).path(percentEncoded: false)) else { return plain }
            let app = regexLiteral(prefix.appID), escaped = regexLiteral(master)
            return ([
                "-s", ",^\(app)/pfx/,pfx/,", "-s", ",^\(app)/pfx$,pfx,",
                "-s", ",^\(escaped)/,master/,", "-s", ",^\(escaped)$,master,",
                "-s", ",^\\(\\(\\.\\./\\)*\\)\\.\\./\(escaped)/,\\1master/,",
                "-C", compat.path(percentEncoded: false), "\(prefix.appID)/pfx", master,
            ], false)
        case .follow:
            let found = LinkedPrefix.links(in: prefix.pfx).filter { fm.fileExists(atPath: $0.target.path(percentEncoded: false)) }
            guard !found.isEmpty else { return plain }
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            let excludes = scratch.appending(path: "excludes"), list = scratch.appending(path: "followed.mtree")
            try Data(found.map { "^" + globLiteral("pfx/" + $0.relative) + "\n" }.joined().utf8).write(to: excludes)
            var mtree = "#mtree\n"
            for link in found {
                let path = link.target.path(percentEncoded: false)
                let mode = ((try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? Int ?? 0o644) & 0o777
                mtree += "./np-followed/pfx/\(mtreeLiteral(link.relative)) type=file mode=\(String(mode, radix: 8)) contents=\(mtreeLiteral(path))\n"
            }
            try Data(mtree.utf8).write(to: list)
            return ([
                "-X", excludes.path(percentEncoded: false), "-s", ",^\\./np-followed/,,",
                "-C", prefix.root.path(percentEncoded: false), "pfx", "@" + list.path(percentEncoded: false),
            ], false)
        }
    }

    static func regexLiteral(_ text: String) -> String {
        text.map { "\\.[]*^$,".contains($0) ? "\\\($0)" : String($0) }.joined()
    }

    static func globLiteral(_ text: String) -> String {
        text.map { "\\*?[".contains($0) ? "\\\($0)" : String($0) }.joined()
    }

    // mtree names: every byte outside a plain set as a three-digit octal escape, so spaces and = stay inside the name.
    static func mtreeLiteral(_ text: String) -> String {
        let plain = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+,:@~".utf8)
        return text.utf8.map { plain.contains($0) ? String(UnicodeScalar($0)) : "\\" + String(format: "%03o", $0) }.joined()
    }

    // The hidden note beside an archive of a linked prefix: .pfx.previous-….tar.xz.master
    static func masterNote(for archive: URL) -> URL {
        archive.deletingLastPathComponent().appending(path: ".\(archive.lastPathComponent).master")
    }

    // xz from Homebrew or MacPorts when one is installed. Why: only the xz tool has the extreme mode (-9e);
    // macOS's tar stops at level 9. Its absence just means level 9. [Claude Opus 5.5, 2026-12-12]
    static func xzTool() -> String? {
        ["/opt/homebrew/bin/xz", "/usr/local/bin/xz", "/opt/local/bin/xz"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // Threads for xz at its highest level: one per 4 GB of memory, at most one per core. Why: each thread at
    // -9 needs about 1 GB, and an archive must not push the Mac into swap. Threads cut the file into blocks,
    // which costs a little size; a prefix makes few blocks, so few threads ever run. [Claude Opus 5.5, 2026-12-12]
    static func xzThreads() -> Int {
        let byMemory = Int(ProcessInfo.processInfo.physicalMemory / (4 << 30))
        return max(1, min(ProcessInfo.processInfo.activeProcessorCount, byMemory))
    }

    // Packs one item of a folder into an .xz-compressed tar at the highest compression on offer: tar piped
    // into xz -9e when xz is installed, otherwise tar's own xz at level 9. [Claude Opus 5.5, 2026-12-12]
    // File flags are left out (--no-fflags). Why: followed or bundled master files carry their lock, which
    // would make the unpacked copy undeletable. [Claude Opus 5.5, 2026-12-13]
    static func compress(folder: URL, item: String, into archive: URL, xz: String? = xzTool()) throws {
        try compress(tarArguments: ["-C", folder.path(percentEncoded: false), item], into: archive, xz: xz)
    }

    static func compress(tarArguments: [String], into archive: URL, xz: String? = xzTool()) throws {
        let threads = xzThreads()
        guard let xz else {
            try Shell.check("/usr/bin/tar", [
                "-cJf", archive.path(percentEncoded: false), "--no-fflags",
                "--options", "xz:compression-level=9,xz:threads=\(threads)",
            ] + tarArguments)
            return
        }
        guard FileManager.default.createFile(atPath: archive.path(percentEncoded: false), contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: archive.path(percentEncoded: false)])
        }
        let output = try FileHandle(forWritingTo: archive)
        defer { try? output.close() }
        let tar = Process(), pack = Process(), pipe = Pipe()
        tar.executableURL = URL(filePath: "/usr/bin/tar")
        tar.arguments = ["-cf", "-", "--no-fflags"] + tarArguments
        tar.standardOutput = pipe
        tar.standardError = FileHandle.nullDevice
        pack.executableURL = URL(filePath: xz)
        pack.arguments = ["-9e", "-T\(threads)", "-c"]
        pack.standardInput = pipe
        pack.standardOutput = output
        pack.standardError = FileHandle.nullDevice
        try pack.run()
        try tar.run()
        tar.waitUntilExit()
        pack.waitUntilExit()
        guard tar.terminationStatus == 0, pack.terminationStatus == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "tar exited \(tar.terminationStatus), xz exited \(pack.terminationStatus)",
            ])
        }
    }

    static func repo(of prefix: WinePrefix) -> URL { prefix.root.appending(path: repoName) }

    // True when something in the prefix is named .git, such as a mod folder cloned with git. Such a prefix gets an
    // archive. Why: git stores a repository inside another as a bare link, so a snapshot silently lacked the
    // whole folder. [Claude Opus 5.6, 2026-12-22]
    static func holdsGitFolder(_ root: URL) -> Bool {
        guard let walker = FileManager.default.enumerator(atPath: root.path(percentEncoded: false)) else { return false }
        while let relative = walker.nextObject() as? String {
            if (relative as NSString).lastPathComponent.lowercased() == ".git" { return true }
        }
        return false
    }

    static let plainAttributes = "* -text -ident -filter !working-tree-encoding -export-ignore -export-subst\n"

    // Makes a store keep every file byte for byte, whatever a .gitattributes in the prefix says; info/attributes
    // outranks those. Why: mods downloaded from GitHub bring one, and snapshots then changed line endings and left
    // out export-ignore files. A store from before this drops its index, so files stored changed are read again;
    // its old snapshots stay as they are. [Claude Opus 5.6, 2026-12-22]
    static func keepBytes(in repo: URL) throws {
        let fm = FileManager.default
        let info = repo.appending(path: "info"), attributes = info.appending(path: "attributes")
        if (try? String(contentsOf: attributes, encoding: .utf8)) == plainAttributes { return }
        try fm.createDirectory(at: info, withIntermediateDirectories: true)
        try? fm.removeItem(at: repo.appending(path: "index"))
        try Data(plainAttributes.utf8).write(to: attributes, options: .atomic)
    }

    // Each snapshot is a commit with no parent, named by a tag. Why no parent: deleting one tag then frees what
    // only that snapshot held; a chain would keep every older one alive. Empty folders, which git does not
    // keep, go in a list file added to the snapshot without touching the prefix. [Claude Opus 5.5, 2026-12-12]
    static func snapshot(_ prefix: WinePrefix, now: Date, git: URL) throws -> URL {
        let repo = repo(of: prefix)
        let fm = FileManager.default
        if !fm.fileExists(atPath: repo.path(percentEncoded: false)) {
            try runGit(git, ["init", "-q", "--bare", repo.path(percentEncoded: false)])
        }
        try keepBytes(in: repo)
        let dir = "--git-dir=\(repo.path(percentEncoded: false))"
        let tree = "--work-tree=\(prefix.pfx.path(percentEncoded: false))"
        try runGit(git, [dir, tree, "add", "-A", "-f", "."])
        try storeMasterFiles(prefix, git: git, dir: dir, tree: tree) // fork: linked prefixes [Claude Opus 5.5, 2026-12-12]

        let empties = emptyDirectories(in: prefix.pfx).joined(separator: "\n")
        let listFile = fm.temporaryDirectory.appending(path: "rosetta-ish-empty-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: listFile) }
        try Data(empties.utf8).write(to: listFile)
        let listBlob = try runGit(git, [dir, "hash-object", "-w", listFile.path(percentEncoded: false)])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try runGit(git, [dir, tree, "update-index", "--add", "--cacheinfo", "100644,\(listBlob),\(emptyDirsName)"])
        let treeID = try runGit(git, [dir, "write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        // Out of the index again, so the next add does not see it as part of the prefix
        try runGit(git, [dir, tree, "update-index", "--force-remove", emptyDirsName])

        let name = uniqueName(stamp(now)) { tags(in: repo).contains($0) }
        let commit = try runGit(git, [dir, "commit-tree", treeID, "-m", name])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try runGit(git, [dir, "tag", name, commit])
        return repo.appending(path: "refs/tags/\(name)")
    }

    // A linked prefix's snapshot holds the master's real files in place of the links, so it restores on its
    // own even after the master is gone. Their contents go in one store per library that every game's
    // store borrows from (git alternates). Why: each runner's files are then kept once per drive, not once
    // per game. Master files are locked and never change, so their hashes are worked out once per master
    // and kept in a list in the shared store. [Claude Opus 5.5, 2026-12-12]
    static func storeMasterFiles(_ prefix: WinePrefix, git: URL, dir: String, tree: String) throws {
        let fm = FileManager.default
        let links = LinkedPrefix.links(in: prefix.pfx).filter { fm.fileExists(atPath: $0.target.path(percentEncoded: false)) }
        guard !links.isEmpty else { return }
        let shared = LinkedPrefix.sharedStore(for: prefix)
        if !fm.fileExists(atPath: shared.path(percentEncoded: false)) {
            try runGit(git, ["init", "-q", "--bare", shared.path(percentEncoded: false)])
        }
        // Relative to the game store's objects folder. Why: the drive may mount under another name later.
        let info = repo(of: prefix).appending(path: "objects/info")
        try fm.createDirectory(at: info, withIntermediateDirectories: true)
        let alternates = info.appending(path: "alternates")
        let borrowed = "../../../\(LinkedPrefix.sharedStoreFolder)/objects\n"
        if (try? String(contentsOf: alternates, encoding: .utf8)) != borrowed {
            try Data(borrowed.utf8).write(to: alternates)
        }

        let known = try masterHashes(for: links, shared: shared, git: git)
        var options: [String] = []
        for link in links {
            guard let entry = known[link.target.path(percentEncoded: false)] else { continue }
            options += ["--cacheinfo", "\(entry.mode),\(entry.hash),\(link.relative)"]
        }
        for start in stride(from: 0, to: options.count, by: 600) {
            try runGit(git, [dir, tree, "update-index", "--add"] + options[start..<min(start + 600, options.count)])
        }
    }

    // Mode and blob hash of each master file the links read, written into the shared store. Hashes come
    // from a list per master (masters/<id> → rosetta-ish-masters/<id> in the store) and only files missing
    // from it are hashed. [Claude Opus 5.5, 2026-12-12]
    static func masterHashes(for links: [LinkedPrefix.Link], shared: URL, git: URL) throws -> [String: (mode: String, hash: String)] {
        let fm = FileManager.default
        let lists = shared.appending(path: "rosetta-ish-masters")
        try fm.createDirectory(at: lists, withIntermediateDirectories: true)
        var known: [String: (mode: String, hash: String)] = [:]
        var listed = Set<String>()
        for master in Set(links.map { masterRoot(of: $0.target) }) {
            let list = lists.appending(path: master.lastPathComponent)
            for line in ((try? String(contentsOf: list, encoding: .utf8)) ?? "").split(separator: "\n") {
                let fields = line.split(separator: " ", maxSplits: 2)
                guard fields.count == 3 else { continue }
                let path = master.appending(path: String(fields[2])).path(percentEncoded: false)
                known[path] = (String(fields[0]), String(fields[1]))
                listed.insert(path)
            }
        }
        let missing = links.map(\.target).filter { !listed.contains($0.path(percentEncoded: false)) }
        for start in stride(from: 0, to: missing.count, by: 400) {
            let chunk = Array(missing[start..<min(start + 400, missing.count)])
            let out = try runGit(git, ["--git-dir=\(shared.path(percentEncoded: false))", "hash-object", "-w", "--"]
                                 + chunk.map { $0.path(percentEncoded: false) })
            let hashes = out.split(separator: "\n").map(String.init)
            guard hashes.count == chunk.count else { throw CocoaError(.fileReadUnknown) }
            var added: [URL: String] = [:]
            for (file, hash) in zip(chunk, hashes) {
                let mode = fm.isExecutableFile(atPath: file.path(percentEncoded: false)) ? "100755" : "100644"
                known[file.path(percentEncoded: false)] = (mode, hash)
                let master = masterRoot(of: file)
                // By components. Why: a folder URL's path can end in a slash, which threw off cutting by length.
                let inside = file.pathComponents.dropFirst(master.pathComponents.count).joined(separator: "/")
                added[master, default: ""] += "\(mode) \(hash) \(inside)\n"
            }
            for (master, lines) in added {
                let list = lists.appending(path: master.lastPathComponent)
                if !fm.fileExists(atPath: list.path(percentEncoded: false)) { fm.createFile(atPath: list.path(percentEncoded: false), contents: nil) }
                let handle = try FileHandle(forWritingTo: list)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(lines.utf8))
            }
        }
        return known
    }

    // masters/<id> for a file inside one.
    static func masterRoot(of file: URL) -> URL {
        var url = file
        while url.pathComponents.count > 1 {
            let parent = url.deletingLastPathComponent()
            if parent.lastPathComponent == "masters" { return url }
            url = parent
        }
        return file.deletingLastPathComponent()
    }

    // Folders with nothing in them, relative to the prefix. The walker gives relative paths itself. Why: a
    // temp or external path can come back as /private/var/… for /var/…, which broke prefix-cutting math.
    // [Claude Opus 5.5, 2026-12-12]
    static func emptyDirectories(in root: URL) -> [String] {
        let fm = FileManager.default
        let rootPath = root.path(percentEncoded: false)
        guard let walker = fm.enumerator(atPath: rootPath) else { return [] }
        var found: [String] = []
        while let relative = walker.nextObject() as? String {
            guard walker.fileAttributes?[.type] as? FileAttributeType == .typeDirectory else { continue }
            let children = (try? fm.contentsOfDirectory(atPath: (rootPath as NSString).appendingPathComponent(relative))) ?? []
            if children.isEmpty { found.append(relative) }
        }
        return found.sorted()
    }

    // Git with none of the user's own settings, hooks or prompts, and its own author. Why: a backup must not
    // depend on, sign with, or trip over whatever git setup the user has. [Claude Opus 5.5, 2026-12-12]
    @discardableResult
    static func runGit(_ git: URL, _ arguments: [String]) throws -> String {
        let settings = [
            "-c", "core.hooksPath=/dev/null", "-c", "core.autocrlf=false", "-c", "core.symlinks=true",
            "-c", "gc.auto=0", "-c", "commit.gpgSign=false", "-c", "tag.gpgSign=false",
            "-c", "user.name=Rosetta-ish", "-c", "user.email=backups@rosetta-ish.invalid",
            "-c", "core.excludesFile=/dev/null", "-c", "core.quotePath=false",
        ]
        let environment = [
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0",
            "HOME": FileManager.default.temporaryDirectory.path(percentEncoded: false),
            "PATH": "/usr/bin:/bin", "LC_ALL": "C",
        ]
        return try Shell.check(git.path(percentEncoded: false), settings + arguments, environment: environment)
    }

    // MARK: Listing

    // Tags read from the store's files, loose and packed. Why not git: the list must still show when the tools
    // were removed since. [Claude Opus 5.5, 2026-12-12]
    static func tags(in repo: URL) -> [String] {
        var names = Set<String>()
        let loose = repo.appending(path: "refs/tags")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: loose.path(percentEncoded: false))) ?? [] {
            names.insert(name)
        }
        if let packed = try? String(contentsOf: repo.appending(path: "packed-refs"), encoding: .utf8) {
            for line in packed.split(separator: "\n") where !line.hasPrefix("#") && !line.hasPrefix("^") {
                let fields = line.split(separator: " ", maxSplits: 1)
                guard fields.count == 2, fields[1].hasPrefix("refs/tags/") else { continue }
                names.insert(String(fields[1].dropFirst("refs/tags/".count)))
            }
        }
        return names.filter { $0.hasPrefix(PrefixStore.backupPrefix + "-") }.sorted()
    }

    // Hook for PrefixStore.backupDetails. A git store's size shows once, on its newest snapshot. Why: the
    // snapshots share it, so giving each the full size would count it many times over in the total.
    // [Claude Opus 5.5, 2026-12-12]
    static func details(of prefix: WinePrefix) -> [PrefixBackup] {
        let fm = FileManager.default
        var found: [PrefixBackup] = []
        let entries = (try? fm.contentsOfDirectory(atPath: prefix.root.path(percentEncoded: false))) ?? []
        for name in entries where name.hasPrefix(PrefixStore.backupPrefix + "-") && name.hasSuffix(archiveSuffix) {
            let url = prefix.root.appending(path: name)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            found.append(PrefixBackup(prefix: prefix, url: url, taken: PrefixStore.backupDate(of: url), bytes: Int64(size)))
        }
        let repo = repo(of: prefix)
        let names = tags(in: repo)
        if let newest = names.last {
            let storeBytes = PrefixStore.directoryBytes(repo)
            for name in names {
                let url = repo.appending(path: "refs/tags/\(name)")
                found.append(PrefixBackup(prefix: prefix, url: url, taken: PrefixStore.backupDate(of: url),
                                          bytes: name == newest ? storeBytes : 0))
            }
        }
        return found
    }

    static func isSnapshot(_ url: URL) -> Bool {
        url.deletingLastPathComponent().path(percentEncoded: false).hasSuffix("/\(repoName)/refs/tags")
            || url.deletingLastPathComponent().path(percentEncoded: false).hasSuffix("/\(repoName)/refs/tags/")
    }

    static func isArchive(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix(PrefixStore.backupPrefix + "-") && url.lastPathComponent.hasSuffix(archiveSuffix)
    }

    // MARK: Deleting and opening

    // Hook for PrefixTools.deleteBackup: true when it was one of ours. The last snapshot takes the whole store
    // with it, which needs no git. [Claude Opus 5.5, 2026-12-12]
    static func delete(_ url: URL) throws -> Bool {
        let fm = FileManager.default
        if isArchive(url) {
            try fm.removeItem(at: url)
            try? fm.removeItem(at: masterNote(for: url)) // fork: linked prefixes [Claude Opus 5.5, 2026-12-12]
            return true
        }
        guard isSnapshot(url) else { return false }
        let repo = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = url.lastPathComponent
        let left = tags(in: repo).filter { $0 != name }
        if left.isEmpty {
            try fm.removeItem(at: repo)
            return true
        }
        guard let git = gitTool() else {
            throw StepFailure(
                step: String(localized: "Delete backup"),
                detail: String(localized: "Deleting one snapshot needs Apple's Command Line Tools, which are no longer installed. Deleting all of this game's snapshots works without them."))
        }
        let dir = "--git-dir=\(repo.path(percentEncoded: false))"
        try runGit(git, [dir, "tag", "-d", name])
        try runGit(git, [dir, "reflog", "expire", "--expire=now", "--all"])
        try runGit(git, [dir, "gc", "--prune=now", "-q"])
        return true
    }

    // A snapshot made into a normal folder beside the prefix, so Finder can show it. Named pfx.extracted-…
    // so the backup list does not count it. [Claude Opus 5.5, 2026-12-12]
    static func extract(_ url: URL) throws -> URL {
        guard let git = gitTool() else {
            throw StepFailure(
                step: String(localized: "Open backup"),
                detail: String(localized: "Opening a snapshot needs Apple's Command Line Tools, which are no longer installed."))
        }
        let fm = FileManager.default
        let repo = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root = repo.deletingLastPathComponent()
        let name = url.lastPathComponent
        let suffix = name.dropFirst(PrefixStore.backupPrefix.count)
        let folderName = uniqueName(extractedPrefix + suffix) {
            fm.fileExists(atPath: root.appending(path: $0).path(percentEncoded: false))
        }
        let folder = root.appending(path: folderName)
        let tarball = fm.temporaryDirectory.appending(path: "rosetta-ish-snapshot-\(UUID().uuidString).tar")
        defer { try? fm.removeItem(at: tarball) }
        try keepBytes(in: repo)
        try runGit(git, ["--git-dir=\(repo.path(percentEncoded: false))", "archive", "--format=tar",
                         "-o", tarball.path(percentEncoded: false), name])
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Shell.check("/usr/bin/tar", ["-xf", tarball.path(percentEncoded: false), "-C", folder.path(percentEncoded: false)])
        let list = folder.appending(path: emptyDirsName)
        if let text = try? String(contentsOf: list, encoding: .utf8) {
            for path in text.split(separator: "\n") where !path.isEmpty && !path.contains("..") {
                try? fm.createDirectory(at: folder.appending(path: String(path)), withIntermediateDirectories: true)
            }
        }
        try? fm.removeItem(at: list)
        return folder
    }

    // Starts Apple's own installer for the Command Line Tools. It shows its own window and asks the user.
    static func installTools() {
        _ = try? Shell.run("/usr/bin/xcode-select", ["--install"])
    }
}
