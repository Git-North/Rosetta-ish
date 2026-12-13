// Attaches, detaches and makes disk images with `diskutil image` on macOS 26 and later, and with hdiutil on
// macOS 15, which has no `diskutil image`. Why: macOS 27 deprecates hdiutil, and on the macOS 27 runners
// `hdiutil create` failed now and then (the D3DMetal tests); the app still supports macOS 15, where hdiutil is
// the only tool. [Claude Opus 5.5, 2026-12-13]

import Foundation

enum DiskImage {

    /// True where `diskutil image` exists (macOS 26 and later).
    static let hasDiskutilImage = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0))

    /// Mounts `image` at `mountPoint`, hidden from Finder. Read-only unless `readOnly` is false.
    static func attach(_ image: URL, at mountPoint: URL, readOnly: Bool = true) throws -> CommandResult {
        let imagePath = image.path(percentEncoded: false), mountPath = mountPoint.path(percentEncoded: false)
        if hasDiskutilImage {
            return try Shell.run("/usr/sbin/diskutil", ["image", "attach", "--nobrowse"]
                + (readOnly ? ["--readOnly"] : []) + ["--mountPoint", mountPath, imagePath])
        }
        return try Shell.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-noverify", "-noautoopen"]
            + (readOnly ? ["-readonly"] : []) + ["-mountpoint", mountPath, imagePath])
    }

    /// Unmounts the image mounted at `mountPoint` and detaches it, forcing it if a plain try fails.
    /// Why diskutil eject on 26+: it is hdiutil detach's named replacement, and ejecting by mount point also
    /// detaches the image's own disk (checked on macOS 27). [Claude Opus 5.5, 2026-12-13]
    @discardableResult
    static func detach(_ mountPoint: URL) -> Bool {
        let path = mountPoint.path(percentEncoded: false)
        let plain = hasDiskutilImage ? ("/usr/sbin/diskutil", ["eject", path]) : ("/usr/bin/hdiutil", ["detach", path])
        let forced = hasDiskutilImage
            ? ("/usr/sbin/diskutil", ["eject", "force", path]) : ("/usr/bin/hdiutil", ["detach", "-force", path])
        if (try? Shell.run(plain.0, plain.1))?.succeeded == true { return true }
        return (try? Shell.run(forced.0, forced.1))?.succeeded == true
    }

    /// Makes a read-only image of `folder`. APFS on macOS 26 and later (`diskutil image` makes no HFS+), HFS+ on
    /// macOS 15. Used by the tests, which only need some image with these files.
    static func create(from folder: URL, to image: URL) throws -> CommandResult {
        let folderPath = folder.path(percentEncoded: false), imagePath = image.path(percentEncoded: false)
        try? FileManager.default.removeItem(at: image)
        if hasDiskutilImage {
            return try Shell.run("/usr/sbin/diskutil", ["image", "create", "from", "--format", "UDRO",
                                                        folderPath, imagePath])
        }
        return try Shell.run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", folderPath, "-format", "UDRO",
                                                  "-fs", "HFS+", "-ov", imagePath])
    }

    /// Makes an empty writable image of `megabytes` with one volume named `volumeName`: APFS on macOS 26 and later,
    /// HFS+ on macOS 15. Used by the tests that need a second volume.
    static func createBlank(megabytes: Int, volumeName: String, to image: URL) throws -> CommandResult {
        let imagePath = image.path(percentEncoded: false)
        try? FileManager.default.removeItem(at: image)
        if hasDiskutilImage {
            return try Shell.run("/usr/sbin/diskutil", ["image", "create", "blank", "--size", "\(megabytes)m",
                                                        "--fs", "APFS", "--volumeName", volumeName, imagePath])
        }
        return try Shell.run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "\(megabytes)m", "-fs", "HFS+",
                                                  "-volname", volumeName, imagePath])
    }
}
