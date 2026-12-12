// Finds byte-identical files across the Wine engines, add-ons and prefixes and makes the duplicates APFS clones
// of one copy, so they share disk blocks until one of them is written. Fork-only, like the rest of Fork/.
// Why clones and not hardlinks: a hardlink is one file under two names, so a write through one name changes
// every copy; a clone is its own file that only shares blocks, and a write to it (or an update that replaces
// it) leaves the others alone. Kept free of app types (Foundation, CryptoKit, Darwin only) so the same file
// can be compiled on its own to measure a Mac read-only. [Claude Opus 5.5, 2026-12-12]

import CryptoKit
import Darwin
import Foundation

enum CloneDedup {

    /// A folder to look in. `label` names it in reports ("Engine crossover-27", "Prefix 230410"). A read-only root
    /// (CrossOver.app, Highball's own engines) is only a source: its files may be cloned from, never replaced. [Claude Opus 5.5, 2026-12-12]
    struct Root: Sendable, Hashable {
        let url: URL
        let label: String
        var writable = true
    }

    /// One regular file as the scan saw it. `ctime` and `mtime` are kept to notice a change before replacing. [Claude Opus 5.5, 2026-12-12]
    struct Entry: Sendable, Hashable {
        let path: String
        let root: Int
        let writable: Bool
        let size: Int64
        let allocated: Int64
        let device: Int32
        let inode: UInt64
        let cloneID: UInt64
        let ctime: timespec
        let mtime: timespec

        static func == (a: Entry, b: Entry) -> Bool { a.path == b.path && a.inode == b.inode }
        func hash(into hasher: inout Hasher) { hasher.combine(path); hasher.combine(inode) }
    }

    /// Files with the same bytes on one volume. `keeper` stays as it is; every file in `duplicates` becomes a
    /// clone of it. `saving` is an estimate: one allocated copy for each clone ID that goes away. [Claude Opus 5.5, 2026-12-12]
    struct Group: Sendable {
        let digest: String
        let keeper: Entry
        let duplicates: [Entry]
        let saving: Int64
    }

    struct Plan: Sendable {
        var groups: [Group] = []
        var scannedFiles = 0
        var scannedBytes: Int64 = 0
        /// Bytes in identical files that are already clones of each other (nothing left to save there).
        var alreadyShared: Int64 = 0
        /// Why files were left out, with counts: "symlink", "hard-linked", "compressed or locked", ...
        var skipped: [String: Int] = [:]
        /// Estimated saving per root label, counted on the root of the duplicate.
        var savingByRoot: [String: Int64] = [:]
        /// Files that have a same-named twin (same last three path parts) in another root with other bytes: another
        /// version, or a file someone changed. Never shared; listed so the user sees what was left alone.
        var differing = 0
        var differingSamples: [String] = []
        /// Identical copies inside read-only roots that could not be made clones (they are left as they are).
        var readOnlyLeft = 0
        var roots: [Root] = []

        var saving: Int64 { groups.reduce(0) { $0 + $1.saving } }
        var duplicateFiles: Int { groups.reduce(0) { $0 + $1.duplicates.count } }
    }

    struct Outcome: Sendable {
        var replaced = 0
        var saving: Int64 = 0
        var leftAlone = 0
        var failures: [String] = []
        var stoppedBecause: String?
    }

    /// Steps of one replacement, named so tests can make a step fail and check nothing was lost. [Claude Opus 5.5, 2026-12-12]
    enum Stage: Sendable { case cloned, metadataCopied, swapped }

    enum Failure: Error, CustomStringConvertible {
        case changed(String)
        case system(String, String, Int32)

        var description: String {
            switch self {
            case .changed(let path): String(localized: "\(path) changed since the scan, left alone.")
            case .system(let what, let path, let code): "\(what) \(path): \(String(cString: strerror(code)))"
            }
        }
    }

    /// Suffix of the temporary clone next to the file it replaces. A leftover one (after a crash) holds the old
    /// copy of a file whose new copy is already in place, so `removeLeftovers` may delete it.
    static let temporaryMarker = ".rosettaish-dedup-"

    // MARK: Scan

    /// Walks `roots` (not following symlinks, not leaving each root's volume) and finds identical files in four
    /// steps, cheapest first: group by volume and size from metadata; hash the first and last 16 KiB of one file
    /// per clone ID; take a full SHA-256 only of what still matches; files that share a clone ID already hold the
    /// same bytes, so they are read once. No file is compared pairwise across the set; `replace` compares one
    /// pair directly right before it swaps. Reads only. Why `minimumSize` 4096 by default: a smaller file fills one
    /// block either way, so it saves little and costs a rename per file. [Claude Opus 5.5, 2026-12-12]
    static func scan(
        _ roots: [Root],
        minimumSize: Int64 = 4096,
        progress: (String) -> Void = { _ in },
        isCancelled: () -> Bool = { false }
    ) -> Plan {
        var plan = Plan()
        plan.roots = roots
        var buckets: [BucketKey: [Entry]] = [:]
        var seenInodes = Set<InodeKey>()
        var twins: [String: [Entry]] = [:]

        for (index, root) in roots.enumerated() {
            if isCancelled() { return plan }
            if root.writable, (try? root.url.resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning == false {
                plan.skipped["folder on a volume without clones", default: 0] += 1
                continue
            }
            progress(String(localized: "Looking through \(root.label)…"))
            walk(root.url) { path, info in
                let kind = info.st_mode & S_IFMT
                if kind == S_IFLNK { plan.skipped["symlink", default: 0] += 1; return }
                guard kind == S_IFREG else { return }
                let name = (path as NSString).lastPathComponent
                if name.contains(temporaryMarker) { plan.skipped["leftover temporary file", default: 0] += 1; return }
                // The same root listed twice, or a root inside another, must not count a file twice.
                guard seenInodes.insert(InodeKey(device: info.st_dev, inode: info.st_ino)).inserted else { return }
                plan.scannedFiles += 1
                plan.scannedBytes += Int64(info.st_size)
                if info.st_nlink > 1 { plan.skipped["hard-linked", default: 0] += 1; return }
                let locked = UInt32(UF_COMPRESSED | UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
                if info.st_flags & locked != 0 { plan.skipped["compressed or locked", default: 0] += 1; return }
                guard Int64(info.st_size) >= minimumSize else { return }
                guard let clone = cloneInfo(path) else { plan.skipped["unreadable", default: 0] += 1; return }
                let entry = Entry(
                    path: path, root: index, writable: root.writable, size: Int64(info.st_size),
                    allocated: Int64(info.st_blocks) * 512, device: info.st_dev, inode: info.st_ino, cloneID: clone,
                    ctime: info.st_ctimespec, mtime: info.st_mtimespec)
                buckets[BucketKey(device: info.st_dev, size: entry.size), default: []].append(entry)
                twins[twinKey(path), default: []].append(entry)
            }
        }

        // What each file holds, as far as the scan had to look: a clone ID shared with no other file of its size
        // needs no reading, a head-and-tail hash that matches nothing else is enough to tell it apart.
        var content: [String: String] = [:]
        let candidates = buckets.values.filter { $0.count > 1 }
        let total = candidates.count
        for (done, bucket) in candidates.enumerated() {
            if isCancelled() { return plan }
            if done % 200 == 0 { progress(String(localized: "Comparing files (\(done) of \(total) sizes)…")) }
            let byClone = Dictionary(grouping: bucket, by: \.cloneID)
            if byClone.count == 1 {
                plan.alreadyShared += bucket[0].size * Int64(bucket.count - 1)
                bucket.forEach { content[$0.path] = "clone:\($0.cloneID)" }
                continue
            }
            var byPartial: [String: [[Entry]]] = [:]
            for clones in byClone.values {
                guard let partial = headAndTail(clones[0]) else {
                    plan.skipped["unreadable", default: 0] += clones.count
                    continue
                }
                byPartial[partial, default: []].append(clones)
            }
            var byDigest: [String: [Entry]] = [:]
            for (partial, sets) in byPartial {
                guard sets.count > 1 || partial.hasPrefix("full:") else {
                    sets[0].forEach { content[$0.path] = partial }
                    plan.alreadyShared += sets[0][0].size * Int64(sets[0].count - 1)
                    continue
                }
                for clones in sets {
                    // A file of 32 KiB or less was read whole for its head-and-tail hash already.
                    let digest = partial.hasPrefix("full:") ? partial : sha256(clones[0]).map { "full:" + $0 }
                    guard let digest else { plan.skipped["unreadable", default: 0] += clones.count; continue }
                    clones.forEach { content[$0.path] = digest }
                    byDigest[digest, default: []] += clones
                }
            }
            for (digest, same) in byDigest where same.count > 1 {
                if let group = group(same, digest: digest, roots: roots, plan: &plan) { plan.groups.append(group) }
            }
        }

        // Same-named twins with other bytes: another size, or the same size on the same volume with other content.
        for (key, entries) in twins where Set(entries.map(\.root)).count > 1 {
            let first = entries[0]
            let differs = entries.contains { other in
                other.size != first.size
                    || (other.device == first.device && content[other.path] != nil && content[first.path] != nil
                        && content[other.path] != content[first.path])
            }
            guard differs else { continue }
            plan.differing += entries.count
            if plan.differingSamples.count < 50 {
                plan.differingSamples.append("\(key) (\(Set(entries.map { roots[$0.root].label }).sorted().joined(separator: ", ")))")
            }
        }
        plan.groups.sort { $0.saving > $1.saving }
        return plan
    }

    /// Turns files with one digest into a group: the keeper's clone cluster first (see `keeperFirst`), then every
    /// writable cluster after it. A cluster with a read-only file in it stays as it is; its writable members
    /// already share that file's blocks. Nil when nothing can change. [Claude Opus 5.5, 2026-12-12]
    private static func group(_ same: [Entry], digest: String, roots: [Root], plan: inout Plan) -> Group? {
        let clusters = Dictionary(grouping: same, by: \.cloneID).values.sorted(by: keeperFirst)
        let keeper = clusters[0].sorted(by: earlierRoot)[0]
        plan.alreadyShared += keeper.size * Int64(same.count - clusters.count)
        var duplicates: [Entry] = []
        var saving: Int64 = 0
        for cluster in clusters.dropFirst() {
            if cluster.contains(where: { !$0.writable }) {
                plan.readOnlyLeft += cluster.filter { !$0.writable }.count
                continue
            }
            duplicates += cluster
            let one = cluster.map(\.allocated).max() ?? 0
            saving += one
            plan.savingByRoot[roots[cluster.map(\.root).min() ?? 0].label, default: 0] += one
        }
        guard !duplicates.isEmpty else { return nil }
        return Group(digest: digest, keeper: keeper, duplicates: duplicates, saving: saving)
    }

    /// The keeper is a copy in a read-only root if there is one (those cannot be replaced, so the others become
    /// their clones), then the copy most files already share (fewest replacements), then the earliest root, so
    /// engines and add-ons are kept and prefixes point at them. [Claude Opus 5.5, 2026-12-12]
    private static func keeperFirst(_ a: [Entry], _ b: [Entry]) -> Bool {
        let fixedA = a.contains { !$0.writable }, fixedB = b.contains { !$0.writable }
        if fixedA != fixedB { return fixedA }
        if a.count != b.count { return a.count > b.count }
        let ra = a.map(\.root).min() ?? 0, rb = b.map(\.root).min() ?? 0
        if ra != rb { return ra < rb }
        return (a.map(\.path).min() ?? "") < (b.map(\.path).min() ?? "")
    }

    // Tie-break for the keeper inside one clone cluster: the earliest root, then the path. [Claude Opus 5.5, 2026-12-12]
    private static func earlierRoot(_ a: Entry, _ b: Entry) -> Bool {
        a.root != b.root ? a.root < b.root : a.path < b.path
    }

    /// The last three parts of a path ("wine/x86_64-windows/d3d11.dll"): how the same file is recognised in two
    /// engines or prefixes whose top folders differ. Only used for the report of differing twins. [Claude Opus 5.5, 2026-12-12]
    private static func twinKey(_ path: String) -> String {
        path.split(separator: "/").suffix(3).joined(separator: "/")
    }

    private struct BucketKey: Hashable { let device: Int32; let size: Int64 }
    private struct InodeKey: Hashable { let device: Int32; let inode: UInt64 }

    /// fts without following links and without crossing into another volume (FTS_XDEV), since clones cannot
    /// cross volumes. Template builds in progress (`pfx.building.*`) are skipped: wineboot is still writing them. [Claude Opus 5.5, 2026-12-12]
    private static func walk(_ root: URL, visit: (String, stat) -> Void) {
        let path = root.path(percentEncoded: false)
        guard let start = strdup(path) else { return }
        defer { free(start) }
        var paths: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(fts) }
        while let node = fts_read(fts) {
            let info = Int32(node.pointee.fts_info)
            let name = String(cString: node.pointee.fts_path)
            switch info {
            case FTS_D:
                if (name as NSString).lastPathComponent.contains(".building.") { fts_set(fts, node, FTS_SKIP) }
            case FTS_F, FTS_SL, FTS_SLNONE:
                if let st = node.pointee.fts_statp { visit(name, st.pointee) }
            default:
                break
            }
        }
    }

    // MARK: Clone IDs

    /// APFS's clone ID of a file: two files with the same one are clones that still share every block.
    /// Read with getattrlist's ATTR_CMNEXT_CLONEID (the buffer is a u_int32 length, then the u_int64). [Claude Opus 5.5, 2026-12-12]
    static func cloneInfo(_ path: String) -> UInt64? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
        var buffer = [UInt8](repeating: 0, count: 32)
        let result = getattrlist(path, &list, &buffer, buffer.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
        guard result == 0 else { return nil }
        return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self) }
    }

    /// Opens the scanned file with O_NOFOLLOW and checks it is still the scanned inode and size, so a file
    /// swapped for a link after the scan is never read through the link. Shared by the hashes and the compare. [Claude Opus 5.5, 2026-12-12]
    private static func openScanned(_ entry: Entry) -> Int32? {
        let fd = open(entry.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_ino == entry.inode, Int64(info.st_size) == entry.size else {
            close(fd)
            return nil
        }
        return fd
    }

    /// Reads exactly `count` bytes at `offset` (pread, retrying short reads). False on an error or early end. [Claude Opus 5.5, 2026-12-12]
    private static func readFully(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int, at offset: off_t) -> Bool {
        var done = 0
        while done < count {
            let got = pread(fd, buffer + done, count - done, offset + off_t(done))
            if got < 0 { if errno == EINTR { continue }; return false }
            if got == 0 { return false }
            done += got
        }
        return true
    }

    /// The scan's second step: SHA-256 of the first and last 16 KiB and the size, as "part:<hex>". A file of 32 KiB
    /// or less is hashed whole instead and comes back as "full:<hex>", since its head and tail are all of it. [Claude Opus 5.5, 2026-12-12]
    static func headAndTail(_ entry: Entry) -> String? {
        let edge = 16 * 1024
        if entry.size <= Int64(2 * edge) { return sha256(entry).map { "full:" + $0 } }
        guard let fd = openScanned(entry) else { return nil }
        defer { close(fd) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: edge, alignment: 16)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        for offset in [off_t(0), off_t(entry.size) - off_t(edge)] {
            guard readFully(fd, buffer, edge, at: offset) else { return nil }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: edge))
        }
        withUnsafeBytes(of: entry.size.littleEndian) { hasher.update(bufferPointer: $0) }
        return "part:" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Streams the whole file through SHA-256 in 1 MiB reads. [Claude Opus 5.5, 2026-12-12]
    static func sha256(_ entry: Entry) -> String? {
        guard let fd = openScanned(entry) else { return nil }
        defer { close(fd) }
        var hasher = SHA256()
        let chunk = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count = read(fd, buffer, chunk)
            if count < 0 { if errno == EINTR { continue }; return nil }
            if count == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Compares one pair byte for byte, right before `replace` swaps. Why, with SHA-256 already equal: the hash
    /// was taken earlier, and this catches an edit or an update that landed since (a race, not a collision). [Claude Opus 5.5, 2026-12-12]
    static func sameBytes(_ a: Entry, _ b: Entry) -> Bool {
        guard a.size == b.size, let fa = openScanned(a) else { return false }
        defer { close(fa) }
        guard let fb = openScanned(b) else { return false }
        defer { close(fb) }
        let chunk = 1 << 20
        let left = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16)
        let right = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16)
        defer { left.deallocate(); right.deallocate() }
        var offset: Int64 = 0
        while offset < a.size {
            let count = Int(min(Int64(chunk), a.size - offset))
            guard readFully(fa, left, count, at: off_t(offset)), readFully(fb, right, count, at: off_t(offset)),
                  memcmp(left, right, count) == 0 else { return false }
            offset += Int64(count)
        }
        return true
    }

    // MARK: Apply

    /// Replaces every duplicate in `plan` with a clone of its group's keeper. `shouldStop` is asked before each
    /// group (a game started, the user cancelled); its answer ends the run. `isOpen` says whether a process holds
    /// a file open; those are left alone. Each replacement is all-or-nothing (see `replace`), so stopping
    /// anywhere leaves every file whole. [Claude Opus 5.5, 2026-12-12]
    static func apply(
        _ plan: Plan,
        shouldStop: () -> String? = { nil },
        isOpen: (Entry) -> Bool = { _ in false },
        progress: (String) -> Void = { _ in }
    ) -> Outcome {
        var outcome = Outcome()
        let total = plan.groups.count
        for (done, group) in plan.groups.enumerated() {
            if let reason = shouldStop() { outcome.stoppedBecause = reason; break }
            if done % 100 == 0 { progress(String(localized: "Sharing identical files (\(done) of \(total))…")) }
            guard unchanged(group.keeper), !isOpen(group.keeper) else {
                outcome.leftAlone += group.duplicates.count
                continue
            }
            var freedClones = Set<UInt64>()
            for duplicate in group.duplicates {
                guard duplicate.writable else { continue }
                if isOpen(duplicate) { outcome.leftAlone += 1; continue }
                do {
                    try replace(duplicate, withCloneOf: group.keeper)
                    outcome.replaced += 1
                    if freedClones.insert(duplicate.cloneID).inserted { outcome.saving += duplicate.allocated }
                } catch Failure.changed {
                    outcome.leftAlone += 1
                } catch {
                    outcome.failures.append(String(describing: error))
                }
            }
        }
        return outcome
    }

    /// True when the file at the entry's path is still the scanned inode with the scanned size and change time. [Claude Opus 5.5, 2026-12-12]
    static func unchanged(_ entry: Entry) -> Bool {
        var info = stat()
        guard lstat(entry.path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFREG && info.st_ino == entry.inode && info.st_dev == entry.device
            && Int64(info.st_size) == entry.size && info.st_nlink == 1
            && info.st_ctimespec.tv_sec == entry.ctime.tv_sec && info.st_ctimespec.tv_nsec == entry.ctime.tv_nsec
    }

    /// Makes `target` a clone of `keeper`, keeping the target's own mode, owner where allowed, flags, ACL,
    /// extended attributes and timestamps. Steps: clone the keeper to a temporary name beside the target, give it
    /// the target's metadata, swap the two names atomically (renamex_np RENAME_SWAP), check the old copy was not
    /// written meanwhile (else swap back), then delete the old copy. A new inode takes the old name, so nothing is
    /// ever written into a file in place: a signed Mach-O keeps its signature, and a process that has the old file
    /// open keeps reading the old inode. Before anything, the pair is compared byte for byte (`sameBytes`), so an
    /// edit since the scan is never overwritten. `fault` lets tests fail a step. [Claude Opus 5.5, 2026-12-12]
    static func replace(
        _ target: Entry, withCloneOf keeper: Entry, fault: (Stage) throws -> Void = { _ in }
    ) throws {
        guard target.writable else { throw Failure.system("Read-only folder, not replaced:", target.path, EPERM) }
        guard target.device == keeper.device else { throw Failure.system("Different volume:", target.path, EXDEV) }
        guard unchanged(target), unchanged(keeper) else { throw Failure.changed(target.path) }
        guard sameBytes(keeper, target) else { throw Failure.changed(target.path) }
        let folder = (target.path as NSString).deletingLastPathComponent
        let name = (target.path as NSString).lastPathComponent
        let temporary = (folder as NSString).appendingPathComponent(".\(name)\(temporaryMarker)\(getpid())")
        unlink(temporary)

        guard clonefile(keeper.path, temporary, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0 else {
            throw Failure.system("Could not clone into", folder, errno)
        }
        var swapped = false
        do {
            try fault(.cloned)
            // A write to the keeper between the check and the clone would put other bytes in the clone.
            guard unchanged(keeper) else { throw Failure.changed(keeper.path) }
            try copyMetadata(from: target.path, to: temporary)
            try fault(.metadataCopied)
            guard unchanged(target) else { throw Failure.changed(target.path) }
            guard renamex_np(temporary, target.path, UInt32(RENAME_SWAP)) == 0 else {
                throw Failure.system("Could not swap in the clone at", target.path, errno)
            }
            swapped = true
            try fault(.swapped)
            // The old file now sits at the temporary name. Its data must not have changed in the meantime.
            var old = stat()
            guard lstat(temporary, &old) == 0, old.st_ino == target.inode, Int64(old.st_size) == target.size,
                  old.st_mtimespec.tv_sec == target.mtime.tv_sec, old.st_mtimespec.tv_nsec == target.mtime.tv_nsec
            else { throw Failure.changed(target.path) }
        } catch {
            if swapped { renamex_np(temporary, target.path, UInt32(RENAME_SWAP)) }
            unlink(temporary)
            throw error
        }
        unlink(temporary)
    }

    /// Clears what clonefile copied from the keeper (its xattrs) and copies the target's own metadata onto the
    /// clone with copyfile (ACL, xattrs, mode, flags, owner where allowed, times). Why clear first: copyfile adds
    /// the target's xattrs but would leave a keeper-only one (a quarantine flag, say) on the clone. [Claude Opus 5.5, 2026-12-12]
    private static func copyMetadata(from source: String, to destination: String) throws {
        let size = listxattr(destination, nil, 0, XATTR_NOFOLLOW)
        if size > 0 {
            var names = [CChar](repeating: 0, count: size)
            let read = listxattr(destination, &names, size, XATTR_NOFOLLOW)
            if read > 0 {
                var start = 0
                for index in 0..<read where names[index] == 0 {
                    let name = names[start..<index].withUnsafeBufferPointer { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
                    removexattr(destination, name, XATTR_NOFOLLOW)
                    start = index + 1
                }
            }
        }
        let flags = copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR | COPYFILE_STAT | COPYFILE_NOFOLLOW)
        guard copyfile(source, destination, nil, flags) == 0 else {
            throw Failure.system("Could not copy the attributes of", source, errno)
        }
    }

    /// Deletes temporary clones a crashed run left behind. Only names with `temporaryMarker` are touched; by the
    /// steps in `replace`, such a file is either a clone not yet swapped in or an old copy already swapped out.
    @discardableResult
    static func removeLeftovers(in roots: [Root]) -> Int {
        var removed = 0
        for root in roots {
            walk(root.url) { path, info in
                guard info.st_mode & S_IFMT == S_IFREG,
                      (path as NSString).lastPathComponent.contains(temporaryMarker) else { return }
                if unlink(path) == 0 { removed += 1 }
            }
        }
        return removed
    }

    // MARK: Open files

    /// (device, inode) of every file any of this user's processes has open, read once with libproc. Why not
    /// lsof per file: thousands of files would take minutes. Files a process only maps (loaded DLLs) are not
    /// listed; the caller refuses to run while Wine runs from these folders at all. [Claude Opus 5.5, 2026-12-12]
    static func openFiles() -> Set<String> {
        var keys = Set<String>()
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return keys }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let listed = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(Int(max(listed, 0))) where pid > 0 {
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0 else { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / MemoryLayout<proc_fdinfo>.stride + 8)
            let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.stride))
            guard got > 0 else { continue }
            for fd in fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var vnode = vnode_fdinfowithpath()
                let size = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnode, size) == size else { continue }
                let st = vnode.pvip.vip_vi.vi_stat
                keys.insert("\(st.vst_dev):\(st.vst_ino)")
            }
        }
        return keys
    }

    static func openKey(_ entry: Entry) -> String { "\(entry.device):\(entry.inode)" }
}
