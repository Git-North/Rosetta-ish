import Testing

@testable import NotProtonApp

@Suite("Supported runners")
struct SupportedRunnersTests {
    @Test("The CrossOver version list leaves out Highball's builds")
    func crossOverListHasNoHighballBuilds() {
        let list = SupportedRunners.crossOverVersionList
        let leaked = SupportedRunners.all.filter { $0.runtime == .highball && list.contains($0.releaseVersion) }
        #expect(leaked.isEmpty, "\(list)")
    }

    // Fails if a Highball build stops offering its AArchX tool, or a CrossOver build starts to:
    // AArchX runs only Highball's x86_64 Wine. [Claude Sonnet 5.5, 2026-12-04]
    @Test("Each Highball build also serves an AArchX tool after its Rosetta one, CrossOver builds do not")
    func highballServesAArchX() throws {
        let build = try #require(SupportedRunners.all.first { $0.id == "x64-crossover26.3-r27" })
        let tools = SupportedRunners.tools(for: [build])
        #expect(tools.map(\.tool.flavor) == [.rosetta, .aarchx])
        #expect(tools.last?.name == "protonish-highball-aarchx-x64-crossover26.3-r27")
        #expect(tools.last?.display == "Highball Wine 11 (r27) - AArchX")
        #expect(tools.last?.tool.prefixArch == .x86_64)
        let crossOver = SupportedRunners.all.filter { $0.runtime == .crossover }
        #expect(!crossOver.flatMap(\.servedTools).contains { $0.flavor == .aarchx })
    }
}
