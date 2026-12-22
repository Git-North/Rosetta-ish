// Tests for the CrossArchitecture flavour: CrossOver Preview's arm64 Wine with Apple's x86-to-arm64
// translator, offered as a third tool beside FEX and Rosetta only where the cloned CrossOver has it.
// [Claude Opus 5.5, 2026-12-12]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("CrossArchitecture runner")
struct CrossArchTests {

    private static let arm41428 = SupportedRunners.all.first { $0.id == "27.0.0.41428-fex" }!
    private static let rosetta40921 = SupportedRunners.all.first { $0.id == "27.0.0.40921" }!
    private static let highball = SupportedRunners.all.first { $0.id == "x64-crossover26.3-r27" }!

    // A runners folder with the given clones; `withCrossArch` also gets CrossOver's translator DLL.
    private func makeRunners(cloning builds: [RunnerBuild], withCrossArch: Set<String>) throws -> URL {
        let fm = FileManager.default
        let runners = fm.temporaryDirectory.appending(path: "np-crossarch-\(UUID().uuidString)")
        for build in builds {
            let root = SupportPaths.clonedRoot(forBuild: build.id, runners: runners)
            try fm.createDirectory(at: root.appending(path: "lib/wine"), withIntermediateDirectories: true)
            guard withCrossArch.contains(build.id) else { continue }
            let dll = root.appending(path: CrossArch.marker)
            try fm.createDirectory(at: dll.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("MZ".utf8).write(to: dll)
        }
        return runners
    }

    // Fails if the 41428 clone with CrossArchitecture stops offering its third tool, or offers it under
    // another name, label, flavour or prefix architecture than FEX's twin.
    @Test("An ARM64 CrossOver build with CrossArchitecture serves it after its FEX and Rosetta tools")
    func servesCrossArch() throws {
        let tools = SupportedRunners.tools(
            for: [Self.arm41428], macOS: MacOSVersion(27), crossArch: [Self.arm41428.id])
        #expect(tools.map(\.tool.flavor) == [.fex, .rosetta, .crossarch])
        let tool = try #require(tools.last)
        #expect(tool.name == "protonish-crossarch-41428")
        #expect(tool.display == "CrossOver 2026 12 11-ARM64 - CrossArchitecture")
        #expect(tool.build == Self.arm41428.id)
        #expect(tool.tool.prefixArch == .arm64)
        #expect(tool.tool.flavor.unixDir == "aarch64-unix")
    }

    // Fails if the tool shows for a clone that has no translator, where CrossOver would fall back
    // to another emulator under a CrossArchitecture label.
    @Test("Without CrossArchitecture in the clone the tool is not offered")
    func hiddenWithoutTranslator() {
        let tools = SupportedRunners.tools(for: [Self.arm41428], macOS: MacOSVersion(27), crossArch: [])
        #expect(tools.map(\.tool.flavor) == [.fex, .rosetta])
    }

    // Fails if CrossArchitecture is offered where Apple's translator can't load (before macOS 27).
    // [Claude Opus 5.6, 2026-12-23]
    @Test("Before macOS 27 it is hidden like the FEX tool, unless an earlier list kept it")
    func needsMacOS27() {
        let hidden = SupportedRunners.tools(for: [Self.arm41428], macOS: MacOSVersion(15), crossArch: [Self.arm41428.id])
        #expect(hidden.map(\.tool.flavor) == [.rosetta])
        let kept = SupportedRunners.tools(
            for: [Self.arm41428], macOS: MacOSVersion(15), keeping: ["protonish-crossarch-41428"],
            crossArch: [Self.arm41428.id])
        #expect(kept.map(\.tool.flavor) == [.rosetta, .crossarch])
    }

    // Fails if an x86-only CrossOver build or a Highball build gains a CrossArchitecture tool: neither
    // runs CrossOver's arm64 Wine.
    @Test("Only CrossOver builds with a FEX tool get a CrossArchitecture twin")
    func onlyArmCrossOver() {
        let all = Set(SupportedRunners.all.map(\.id))
        let tools = SupportedRunners.tools(
            for: [Self.rosetta40921, Self.highball], macOS: MacOSVersion(27), crossArch: all)
        #expect(!tools.contains { $0.tool.flavor == .crossarch })
    }

    // Fails if the folder check misses CrossOver's translator, or finds it in a clone without one.
    @Test("CrossArch.builds finds the clones holding libcrossarchitecture.dll")
    func detectsClones() throws {
        let runners = try makeRunners(
            cloning: [Self.arm41428, Self.rosetta40921], withCrossArch: [Self.arm41428.id])
        defer { try? FileManager.default.removeItem(at: runners) }
        #expect(CrossArch.builds(in: runners) == [Self.arm41428.id])
        #expect(!CrossArch.present(inRoot: SupportPaths.clonedRoot(forBuild: Self.rosetta40921.id, runners: runners)))
    }

    // Fails if the tool list written for Steam leaves the tool out, or lists it with another flavour
    // than the dylib and run script read.
    @Test("The compatibility tool list names it with the crossarch flavour")
    func listedForSteam() throws {
        let runners = try makeRunners(cloning: [Self.arm41428], withCrossArch: [Self.arm41428.id])
        defer { try? FileManager.default.removeItem(at: runners) }
        let file = runners.appending(path: "tools.tsv")
        let tools = CompatToolList.installed(runners: runners, file: file)
        let line = CompatToolList.contents(tools.filter { $0.tool.flavor == .crossarch })
        if MacOSVersion.running >= MacOSVersion(27) {
            #expect(line == "protonish-crossarch-41428\t27.0.0.41428-fex\tcrossarch\tcrossover\tCrossOver 2026 12 11-ARM64 - CrossArchitecture\n")
        } else {
            #expect(line.isEmpty)
        }
    }

    // Fails if a CrossArchitecture prefix template is counted apart from FEX's: both are the same
    // aarch64-unix folder.
    @Test("It shares the FEX prefix template")
    func sharesTemplate() {
        #expect(!CompatTool.Flavor.templateFlavors.contains(.crossarch))
        #expect(CompatTool.Flavor.crossarch.runsArm64Wine)
        #expect(CompatTool.Flavor.crossarch.name == "CrossArchitecture")
    }
}
