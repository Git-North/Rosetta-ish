// Tests for the macOS support table and its warning (Fork/MacOSSupport.swift). They fail when a warning
// stops appearing for a Mac outside an item's range, when it appears inside the range, or when a build,
// tool or add-on the app can install has no row in the table. [Claude Sonnet 5.5, 2026-12-13]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("macOS support warnings")
struct MacOSSupportTests {

    private let range = MacOSRequirement(minimum: MacOSVersion(14), supportedThrough: 27)

    // Fails if a Mac older than the minimum is not told which macOS the item needs, or if the sentence
    // names a different version than the table's.
    @Test("older than the minimum says what it needs")
    func older() throws {
        let text = try #require(MacOSSupport.warning(for: range, running: MacOSVersion(13, 6)))
        #expect(text == "Needs macOS 14 or later; this Mac runs macOS 13.6.")
    }

    // Fails if the edges of the range warn: the minimum itself and the newest named major are both fine,
    // minor versions of that major included.
    @Test("inside the range says nothing")
    func inRange() {
        #expect(MacOSSupport.warning(for: range, running: MacOSVersion(14)) == nil)
        #expect(MacOSSupport.warning(for: range, running: MacOSVersion(26, 4)) == nil)
        #expect(MacOSSupport.warning(for: range, running: MacOSVersion(27, 3)) == nil)
    }

    // Fails if a Mac newer than the newest macOS the sources name gets no warning, or the warning does
    // not say which macOS the item was made for.
    @Test("newer than the newest named macOS says so")
    func newer() throws {
        let text = try #require(MacOSSupport.warning(for: range, running: MacOSVersion(28)))
        #expect(text == "Made for macOS up to 27; it may not work on macOS 28.")
    }

    // Fails if an item the sources say nothing about stops saying so. Every Mac gets it, old or new.
    @Test("nothing known says nobody has said")
    func unknown() {
        for version in [MacOSVersion(15), MacOSVersion(27, 3), MacOSVersion(28)] {
            #expect(MacOSSupport.warning(for: MacOSRequirement(), running: version)
                == "Nobody has said which macOS versions this supports.")
        }
    }

    // Fails if an item with a minimum but no upper bound is flagged on today's macOS, or not flagged on
    // a macOS newer than the table was checked on.
    @Test("no upper bound warns only past the macOS the table was checked on")
    func untested() throws {
        let open = MacOSRequirement(minimum: MacOSVersion(26, 4))
        #expect(MacOSSupport.warning(for: open, running: MacOSVersion(MacOSSupport.checkedMajor, 3)) == nil)
        let text = try #require(MacOSSupport.warning(for: open, running: MacOSVersion(MacOSSupport.checkedMajor + 1)))
        #expect(text == "Nobody has said whether this works on macOS \(MacOSSupport.checkedMajor + 1).")
    }

    // Fails if a feature that needs a newer macOS than the item itself (MetalSharp's 32-bit programs)
    // is not mentioned, or is mentioned on a Mac that has it.
    @Test("a limit adds its sentence only below its version")
    func limit() throws {
        let requirement = MacOSRequirement(
            minimum: MacOSVersion(15), supportedThrough: 28,
            limits: [MacOSLimit(from: MacOSVersion(26, 4), message: "Before macOS 26.4, 32-bit Windows programs do not run.")])
        #expect(MacOSSupport.warning(for: requirement, running: MacOSVersion(26, 3))
            == "Before macOS 26.4, 32-bit Windows programs do not run.")
        #expect(MacOSSupport.warning(for: requirement, running: MacOSVersion(26, 4)) == nil)
    }

    // Fails if merged requirements stop taking the strictest of each part.
    @Test("merging takes the newest minimum and the lowest upper bound")
    func merging() {
        let merged = MacOSRequirement.merging([
            MacOSRequirement(minimum: MacOSVersion(14), supportedThrough: nil),
            MacOSRequirement(minimum: MacOSVersion(26, 4), supportedThrough: 27),
            MacOSRequirement(minimum: nil, supportedThrough: 28),
        ])
        #expect(merged.minimum == MacOSVersion(26, 4))
        #expect(merged.supportedThrough == 27)
    }

    // Fails if a tool's translator stops adding its own limit: FEX needs 26.4 and CrossArchitecture 27 in
    // CrossOver's builds, and every Rosetta tool ends with macOS 27.
    @Test("a tool takes its translator's range on top of its build's")
    func toolRanges() throws {
        let preview = try #require(SupportedRunners.all.first { $0.id == "27.0.0.41428-fex" })
        let fex = try #require(preview.tools.first { $0.flavor == .fex })
        let rosetta = try #require(preview.tools.first { $0.flavor == .rosetta })
        let crossArch = fex.crossArchTool
        #expect(MacOSSupport.warning(for: MacOSSupport.requirement(for: fex, build: preview), running: MacOSVersion(26, 0))
            == "Needs macOS 26.4 or later; this Mac runs macOS 26.")
        #expect(MacOSSupport.warning(for: MacOSSupport.requirement(for: crossArch, build: preview), running: MacOSVersion(26, 5))
            == "Needs macOS 27 or later; this Mac runs macOS 26.5.")
        #expect(MacOSSupport.warning(for: MacOSSupport.requirement(for: rosetta, build: preview), running: MacOSVersion(27, 3)) == nil)
        #expect(MacOSSupport.warning(for: MacOSSupport.requirement(for: rosetta, build: preview), running: MacOSVersion(28))
            == "Made for macOS up to 27; it may not work on macOS 28.")
        // FEX needs no Rosetta, so macOS 28 only gets the "nobody has said" sentence
        #expect(MacOSSupport.warning(for: MacOSSupport.requirement(for: fex, build: preview), running: MacOSVersion(28))
            == "Nobody has said whether this works on macOS 28.")
    }

    // Fails if MetalSharp's FEX tool picks up CrossOver's FEX minimum (26.4 is for 32-bit programs there,
    // and its own libwow64fex.so is built for macOS 15), which would hide the real 32-bit limit.
    @Test("MetalSharp's FEX tool does not take CrossOver's FEX minimum")
    func metalSharp() throws {
        let build = try #require(SupportedRunners.all.first { $0.runtime == .metalsharp })
        let tool = try #require(build.tools.first)
        #expect(MacOSSupport.warning(for: MacOSSupport.requirement(for: tool, build: build), running: MacOSVersion(15, 5))
            == "Before macOS 26.4, 32-bit Windows programs do not run.")
        #expect(MacOSSupport.warning(for: MacOSSupport.requirement(for: tool, build: build), running: MacOSVersion(27, 3)) == nil)
    }

    // Fails if a build's lines repeat one sentence per tool, or lose the tool's name when its tools disagree.
    @Test("a build's lines name the translator only when its tools disagree")
    func lines() throws {
        let preview = try #require(SupportedRunners.all.first { $0.id == "27.0.0.41428-fex" })
        let tools = preview.tools
        let on26 = MacOSSupport.lines(for: preview, tools: tools, running: MacOSVersion(26, 0))
        #expect(on26 == ["FEX: Needs macOS 26.4 or later; this Mac runs macOS 26."])
        let on27 = MacOSSupport.lines(for: preview, tools: tools, running: MacOSVersion(27, 3))
        #expect(on27.isEmpty)
        let old = MacOSSupport.lines(for: preview, tools: tools, running: MacOSVersion(13, 0))
        #expect(old == [
            "FEX: Needs macOS 26.4 or later; this Mac runs macOS 13.",
            "Rosetta: Needs macOS 14 or later; this Mac runs macOS 13.",
        ])
    }

    // MARK: The table covers everything the app installs or sets up

    // Fails when a CrossOver, Highball, Whisky or MetalSharp build is pinned without a table row, the
    // reminder to look its macOS range up before it ships.
    @Test("every pinned build has a table entry")
    func buildsCovered() {
        for build in SupportedRunners.all {
            #expect(MacOSSupport.table[MacOSSupport.buildKey(build)] != nil, "no entry for \(build.id) (\(MacOSSupport.buildKey(build)))")
        }
    }

    // Fails when a tool the app serves (Rosetta, FEX, CrossArchitecture, AArchX) has a translator key
    // without a row, or a row the table does not know.
    @Test("every served tool has every key it needs")
    func toolsCovered() {
        for build in SupportedRunners.all {
            for tool in build.servedTools {
                for key in MacOSSupport.keys(for: tool, build: build) {
                    #expect(MacOSSupport.table[key] != nil, "no entry \(key) for \(tool.name)")
                }
            }
        }
        for flavor in CompatTool.Flavor.allCases {
            let tool = CompatTool(name: "x", flavor: flavor, display: "x")
            for runtime in RuntimeKind.allCases {
                let build = RunnerBuild(bundleVersion: "x", releaseVersion: "x", flavor: nil, loaderSHA256: "", cleanNtdll: [:], patchedNtdll: [:], runtime: runtime)
                #expect(MacOSSupport.keys(for: tool, build: build).dropFirst().allSatisfy { MacOSSupport.table[$0] != nil })
            }
        }
    }

    // Fails when an add-on is added to ForkAddons, or D3DMetal is renamed, without a table row.
    @Test("every add-on and D3DMetal have a table entry")
    func addonsCovered() {
        for addon in ForkAddons.all {
            #expect(MacOSSupport.table[addon.folder] != nil, "no entry for \(addon.folder)")
        }
        #expect(MacOSSupport.table["d3dmetal"] != nil)
    }

    // Fails when an entry loses its source or date: every number must say where it came from.
    @Test("every entry names its source and the day it was checked")
    func sourced() {
        for (key, entry) in MacOSSupport.table {
            #expect(!entry.source.isEmpty && !entry.checked.isEmpty && !entry.notes.isEmpty, "\(key)")
        }
    }

    // Fails when a Highball engine's table minimum drifts from the minMacOS in its own manifest. Skipped
    // when the app has not been built yet, since the manifests live in the generated payload folder.
    @Test("Highball minimums match the engines' own manifests")
    func manifests() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/NotProtonApp/Resources/payload/highball-engines")
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "json" {
            let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            guard let id = object["id"] as? String, let minimum = object["minMacOS"] as? String,
                  let entry = MacOSSupport.table[id] else { continue }
            let parts = minimum.split(separator: ".").compactMap { Int($0) }
            #expect(entry.minimum == MacOSVersion(parts.first ?? 0, parts.count > 1 ? parts[1] : 0), "\(id)")
        }
    }
}
