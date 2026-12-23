// Leaves Apple's D3DMetal out of a Highball engine while it is unpacked. Why: Highball's runtime archive
// (Sikarugir's Template) carries D3DMetal, and Rosetta-ish's rule is that D3DMetal comes only from the disk
// image the user imports from Apple. HighballKit's EngineStore unpacks with a fixed `tar -xf` and has no
// exclude hook, so the archive is first copied, entry by entry, without the D3DMetal folders, and the engine
// is installed from that copy. The excluded entries are never read out of the archive into a file.
// [Claude Sonnet 5.5, 2026-12-23]

import Foundation
import HighballKit

public enum D3DMetalFilter {

    /// tar patterns for everything of Apple's inside the Template: the renderer folder and the `apple_gptk`
    /// link that points at it, plus the framework and shared library by name in case a later Template lays
    /// them out elsewhere. Wildcards match across `/` in tar, so one pattern covers every depth. A pattern
    /// that names a folder also drops everything below it. [Claude Sonnet 5.5, 2026-12-23]
    public static let excludePatterns = [
        "*/renderer/d3dmetal", "*/renderer/apple_gptk", "*/D3DMetal.framework", "*/libd3dshared.dylib",
    ]

    /// Words that must not appear in any entry name that is left. The check after the copy: a Template that
    /// hides D3DMetal under a name the patterns do not know stops the install instead of unpacking it.
    static let forbiddenWords = ["d3dmetal", "d3dshared", "apple_gptk", "gptk"]

    /// True for the component that holds the Template: the one unpacked into `frameworks`. Why not by name:
    /// the Template's version is in its file name and changes with every Highball release.
    public static func applies(to component: EngineManifest.Component) -> Bool {
        component.extract?.into == "frameworks"
    }

    /// True for a component that is D3DMetal itself, which r26 and r28 pin beside the Template. Nothing else is in it,
    /// so it is not even downloaded. By place and licence too, in case a later manifest names it differently. The
    /// `d3dmetal-tsshim` component is Highball's own MIT code and stays. [Claude Opus 5.6, 2026-12-23]
    public static func isD3DMetal(_ name: String, _ component: EngineManifest.Component) -> Bool {
        let into = component.extract?.into ?? ""
        return name == "d3dmetal" || into == "renderers/d3dmetal" || into.hasPrefix("renderers/d3dmetal/")
            || component.license?.hasPrefix("apple-gptk-license") == true
    }

    /// Entry names in `listing` that the filter should have removed. Pure, so a test can drive it.
    public static func leftovers(in listing: [String]) -> [String] {
        listing.filter { entry in
            let lower = entry.lowercased()
            return forbiddenWords.contains { lower.contains($0) }
        }
    }

    /// Writes `<directory>/<name>` as a copy of `archive` without the D3DMetal entries and returns it. The
    /// copy is a plain tar, so it needs no compressor and `tar -xf` reads it the same. Throws, and leaves no
    /// copy behind, when tar fails or an entry that looks like D3DMetal is left. [Claude Sonnet 5.5, 2026-12-23]
    public static func copy(_ archive: URL, withoutD3DMetalInto directory: URL, name: String = "runtime-filtered.tar",
                            tar: String = "/usr/bin/tar") throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let output = directory.appending(path: name)
        try? FileManager.default.removeItem(at: output)
        var arguments = ["-cf", output.path]
        for pattern in excludePatterns { arguments += ["--exclude", pattern] }
        // `@archive` makes tar copy that archive's entries into the new one instead of reading files
        arguments.append("@" + archive.path)
        do {
            _ = try run(tar, arguments)
            let listing = try run(tar, ["-tf", output.path]).split(separator: "\n").map(String.init)
            let left = leftovers(in: listing)
            guard left.isEmpty else {
                throw HighballError.failed("The runtime archive still holds D3DMetal files after filtering (\(left.prefix(3).joined(separator: ", "))). Nothing was installed.")
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        return output
    }

    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        // Read before waiting: a listing larger than the pipe buffer would otherwise block tar for good
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let message = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw HighballError.failed("tar failed (\(process.terminationStatus)): \(text)")
        }
        return String(decoding: data, as: UTF8.self)
    }
}
