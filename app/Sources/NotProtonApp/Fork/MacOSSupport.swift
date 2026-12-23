// Which macOS versions each engine, add-on and runner tool is known to support, and the short warning the app
// shows when the running macOS is outside that range. Why a table and not checks scattered through the views:
// the numbers need their source and date next to them, and one pure function makes them testable. Every number
// below was read from the project's own words (README, release notes, requirements table, the Mach-O minimum
// OS of an installed copy) on the date in `checked`; where nothing says, the field is nil, never a guess.
// The warning never blocks anything; `loads` keeps an arm64 tool off Steam's list below its minimum.
// [Claude Opus 5.6, 2026-12-23]

import Foundation

// A macOS version as "major.minor". Why not OperatingSystemVersion: it is not Comparable, and the patch
// level never matters here. [Claude Sonnet 5.5, 2026-12-13]
struct MacOSVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int

    init(_ major: Int, _ minor: Int = 0) {
        self.major = major
        self.minor = minor
    }

    init(_ version: OperatingSystemVersion) {
        self.init(version.majorVersion, version.minorVersion)
    }

    static var running: MacOSVersion { MacOSVersion(ProcessInfo.processInfo.operatingSystemVersion) }

    static func < (a: MacOSVersion, b: MacOSVersion) -> Bool {
        (a.major, a.minor) < (b.major, b.minor)
    }

    // "27" for 27.0, "26.4" otherwise, as Apple writes them
    var description: String { minor == 0 ? "\(major)" : "\(major).\(minor)" }
}

// A part of an item that only works from some macOS on, while the rest works earlier. [Claude Sonnet 5.5, 2026-12-13]
struct MacOSLimit: Sendable, Equatable {
    let from: MacOSVersion
    // The whole sentence, already localized: it names its own version, so a translation can order it freely
    let message: String
}

// One row of the table. `minimum` is the oldest macOS the source says it runs on; `supportedThrough` is the
// newest macOS major the source says it was made or tested for (nil: the source names none).
struct MacOSSupportEntry: Sendable, Equatable {
    let name: String
    let minimum: MacOSVersion?
    let supportedThrough: Int?
    var limits: [MacOSLimit] = []
    // What this project itself has seen work, from its own session notes; display only, never a limit
    var testedHere: String?
    let notes: String
    let source: String
    let checked: String

    var requirement: MacOSRequirement {
        MacOSRequirement(minimum: minimum, supportedThrough: supportedThrough, limits: limits, sources: [source])
    }
}

// What the warning function reads: one entry, or several merged (a tool runs on its build's Wine and also
// needs its translator, so it takes the strictest of both).
struct MacOSRequirement: Sendable, Equatable {
    var minimum: MacOSVersion?
    var supportedThrough: Int?
    var limits: [MacOSLimit] = []
    var sources: [String] = []

    // Newest minimum, lowest upper bound, all limits. Why: a tool is only as new-proof as its weakest part.
    static func merging(_ requirements: [MacOSRequirement]) -> MacOSRequirement {
        MacOSRequirement(
            minimum: requirements.compactMap(\.minimum).max(),
            supportedThrough: requirements.compactMap(\.supportedThrough).min(),
            limits: requirements.flatMap(\.limits),
            sources: requirements.flatMap(\.sources)
        )
    }
}

enum MacOSSupport {

    // The newest macOS major that existed when the table was last checked. Why: for an item with no stated
    // upper bound, a Mac newer than this is one nobody could have tested on yet, and the app says so.
    static let checkedMajor = 27

    // MARK: The warning

    // nil when the running macOS is inside what the sources say; otherwise one short sentence. Four cases:
    // older than the minimum, newer than the newest macOS the sources name, newer than the table itself
    // (no upper bound given), and nothing known at all. A limit (a feature that needs a newer macOS than
    // the item itself) adds a sentence after the first three. [Claude Sonnet 5.5, 2026-12-13]
    static func warning(for requirement: MacOSRequirement, running: MacOSVersion) -> String? {
        if let minimum = requirement.minimum, running < minimum {
            return String(localized: "Needs macOS \(minimum.description) or later; this Mac runs macOS \(running.description).")
        }
        var sentences: [String] = []
        if let through = requirement.supportedThrough, running.major > through {
            sentences.append(String(localized: "Made for macOS up to \(through); it may not work on macOS \(running.description)."))
        } else if requirement.minimum == nil && requirement.supportedThrough == nil && requirement.limits.isEmpty {
            sentences.append(String(localized: "Nobody has said which macOS versions this supports."))
        } else if requirement.supportedThrough == nil && running.major > checkedMajor {
            sentences.append(String(localized: "Nobody has said whether this works on macOS \(running.description)."))
        }
        for limit in requirement.limits where running < limit.from {
            sentences.append(limit.message)
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    static func warning(forKey key: String, running: MacOSVersion = .running) -> String? {
        guard let entry = table[key] else {
            return warning(for: MacOSRequirement(), running: running)
        }
        return warning(for: entry.requirement, running: running)
    }

    // MARK: Which entries a runner tool or build uses

    // The table keys a tool depends on: its build's own, then its translator's. Why a key per translator:
    // Rosetta 2 ends in macOS 28 for every tool built on it, FEX needs macOS 26.4 only in CrossOver's build,
    // and CrossArchitecture and AArchX each have their own minimum. [Claude Sonnet 5.5, 2026-12-13]
    static func keys(for tool: CompatTool, build: RunnerBuild) -> [String] {
        var keys = [buildKey(build)]
        switch tool.flavor {
        case .rosetta: keys.append("rosetta")
        case .fex: if build.runtime == .crossover { keys.append("crossover-fex") }
        case .crossarch: keys.append("crossarch")
        case .aarchx: keys.append("aarchx")
        }
        return keys
    }

    // The key of a build's own row. An unpinned CrossOver build has none, and the test that every pinned
    // build has an entry then fails, which is the reminder to add one.
    static func buildKey(_ build: RunnerBuild) -> String {
        switch build.runtime {
        case .highball: build.bundleVersion
        case .whisky: "whisky-\(build.bundleVersion)"
        case .metalsharp: "metalsharp-\(build.bundleVersion)"
        case .crossover:
            if build.bundleVersion.hasPrefix("26.3.") { "crossover-26.3" }
            else if build.bundleVersion.hasPrefix("27.0.0.") { "crossover-preview-27" }
            else { "crossover-\(build.bundleVersion)" }
        }
    }

    static func requirement(for tool: CompatTool, build: RunnerBuild) -> MacOSRequirement {
        MacOSRequirement.merging(keys(for: tool, build: build).map { table[$0]?.requirement ?? MacOSRequirement() })
    }

    // Whether a tool goes on Steam's list: an arm64 one (FEX, CrossArchitecture) only from its own minimum on.
    // Why hide it and not just warn: below that macOS its translator lacks a system function it can't start without
    // (FEX) or was built by Apple for a newer system (CrossArchitecture), and the build's Rosetta tool works. Other
    // tools stay with a warning, as nothing shows that they fail. Why not one gate at 26.0, as before: it listed both
    // too early and hid MetalSharp, which runs from macOS 15. A tool an earlier install listed stays (`keeping` in
    // SupportedRunners.tools, upstream's rule): games may be set to it. [Claude Opus 5.6, 2026-12-23]
    static func loads(_ tool: InstalledTool, on running: MacOSVersion) -> Bool {
        guard tool.tool.flavor.runsArm64Wine, let build = SupportedRunners.build(id: tool.build),
              let minimum = requirement(for: tool.tool, build: build).minimum
        else { return true }
        return running >= minimum
    }

    // The tools whose macOS range the app shows for a build: all it can serve, or the build's own when there is none.
    // Hidden ones are in too, so the Details row says why FEX or CrossArchitecture is missing from Steam.
    // CrossArchitecture still needs a clone that has it. [Claude Opus 5.6, 2026-12-23]
    static func shownTools(of build: RunnerBuild) -> [CompatTool] {
        let shown = SupportedRunners.tools(for: [build], macOS: MacOSVersion(.max)).map(\.tool)
        return shown.isEmpty ? build.tools : shown
    }

    // One line per distinct warning among a build's tools, for its Details row. A line names the tool's
    // translator when the tools disagree ("FEX: Needs macOS 26.4 or later..."), and none when they agree.
    static func lines(for build: RunnerBuild, tools: [CompatTool]? = nil, running: MacOSVersion = .running) -> [String] {
        let tools = tools ?? build.tools
        let found = tools.compactMap { tool in
            warning(for: requirement(for: tool, build: build), running: running).map { (tool, $0) }
        }
        let distinct = Set(found.map(\.1))
        if distinct.count <= 1 && found.count == tools.count { return distinct.sorted() }
        var lines: [String] = []
        for (tool, text) in found {
            let line = "\(tool.flavor.name): \(text)"
            if !lines.contains(line) { lines.append(line) }
        }
        return lines
    }

    // The sources behind a build's warning, for the row's small print
    static func sources(for build: RunnerBuild, tools: [CompatTool]? = nil) -> String {
        var seen: [String] = []
        for tool in tools ?? build.tools {
            for source in requirement(for: tool, build: build).sources where !seen.contains(source) { seen.append(source) }
        }
        return seen.joined(separator: " · ")
    }

    // MARK: The table

    // Every item the app installs or sets up has a key here; MacOSSupportTests fails when one is missing.
    // Keys: pinned builds (`buildKey`), runner translators (rosetta, crossover-fex, crossarch, aarchx), the
    // add-ons' folder names (ForkAddons) and d3dmetal.
    static let table: [String: MacOSSupportEntry] = {
        var table: [String: MacOSSupportEntry] = [:]
        for entry in entries { table[entry.0] = entry.1 }
        return table
    }()

    private static let cwTable = "CodeWeavers CrossOver Mac system requirements table"
    private static let highballReadme = "gauthierpiarrette/highball-engine README"

    // A Highball engine's `minMacOS` is the one its own manifest carries (Resources/payload/highball-engines).
    // The upper bound is the engine README's sentence that the Intel line "stays the default for every macOS
    // up to 27", which is also where Apple's Rosetta 2 ends.
    private static func highball(_ revision: String, minimum: MacOSVersion, note: String = "") -> (String, MacOSSupportEntry) {
        let id = "x64-crossover26.3-\(revision)"
        return (id, MacOSSupportEntry(
            name: "Highball Wine 11 (\(revision))", minimum: minimum, supportedThrough: 27,
            testedHere: revision == "r27" ? "macOS 27.3 outside Steam: wineboot, 32-bit and 64-bit cmd (2026-12-04)" : nil,
            notes: note.isEmpty ? "Wine 11 (CrossOver 26.3) run by Rosetta 2." : note,
            source: "Highball engine manifest minMacOS \(minimum.description); \(highballReadme) says the Intel line stays the default up to macOS 27 (2026-12-13)",
            checked: "2026-12-13"))
    }

    private static let entries: [(String, MacOSSupportEntry)] = [
        // MARK: CrossOver
        ("crossover-26.3", MacOSSupportEntry(
            name: "CrossOver 26.3", minimum: MacOSVersion(11, 1), supportedThrough: 27,
            notes: "The table shows CrossOver 26 on every macOS from Catalina to Golden Gate (27.0). 11.1 is the Apple silicon minimum in its footnote. Runs under Rosetta 2.",
            source: "\(cwTable) (codeweavers.com/products/more-information/differentiators)", checked: "2026-12-13")),
        ("crossover-preview-27", MacOSSupportEntry(
            name: "CrossOver 27 Preview", minimum: MacOSVersion(14), supportedThrough: nil,
            testedHere: nil,
            notes: "Apple silicon only. CodeWeavers names no newest macOS for the previews. The Rosetta tools stop at macOS 27 (see rosetta); the FEX and CrossArchitecture tools have their own entries.",
            source: "CodeWeavers blog \"What's in and what's out for CrossOver 27\" (2026-06-11); LSMinimumSystemVersion 14.0 and Wine loader minos 14.0 read from the installed Preview 41428 and 41073 (2026-12-13)",
            checked: "2026-12-13")),
        ("crossover-fex", MacOSSupportEntry(
            name: "CrossOver FEX tool", minimum: MacOSVersion(26, 4), supportedThrough: nil,
            notes: "Needs no Rosetta. Its translator libraries libwow64fex.so and libarm64ecfex.so are built for macOS 26.4. Both FEX libraries need the system function thread_set_x86_64_compat, so before that no Windows program runs with them and the tool is not added to Steam's list (one an earlier install listed stays there). Previews 40921, 41069 and 41303 were not checked.",
            source: "LC_BUILD_VERSION minos 26.4 of lib/wine/aarch64-unix/libwow64fex.so, read with vtool from CrossOver Preview 41428 and the 41073 clone (2026-12-13); thread_set_x86_64_compat is a strong import of both libraries, read with nm from the 41428 clone (2026-12-23)",
            checked: "2026-12-13")),
        ("crossarch", MacOSSupportEntry(
            name: "CrossArchitecture tool", minimum: MacOSVersion(27), supportedThrough: nil,
            notes: "Apple's x86-to-arm64 translator, shipped inside CrossOver Preview 41428 and later only. Needs no Rosetta. Before macOS 27 the tool is not added to Steam's list (one an earlier install listed stays there).",
            source: "LC_BUILD_VERSION minos 27.0 of CrossArchitecture.framework in CrossOver Preview 41428 (2026-12-13)",
            checked: "2026-12-13")),

        // MARK: Highball engines
        highball("r19", minimum: MacOSVersion(14)),
        highball("r25", minimum: MacOSVersion(14)),
        highball("r26", minimum: MacOSVersion(27), note: "Wine 11 with Apple's D3DMetal 4.0 beta 3, which its manifest says needs macOS 27."),
        highball("r27", minimum: MacOSVersion(14)),
        highball("r28", minimum: MacOSVersion(27), note: "Wine 11 with Apple's D3DMetal 4.0 beta 3, which its manifest says needs macOS 27."),
        highball("r29", minimum: MacOSVersion(14)),
        highball("r31", minimum: MacOSVersion(14)),
        highball("r33", minimum: MacOSVersion(14)),
        highball("r35", minimum: MacOSVersion(14)),

        // MARK: Other engines
        ("whisky-4.8.11", MacOSSupportEntry(
            name: "Whisky Wine 4.8.11", minimum: MacOSVersion(15), supportedThrough: 27,
            testedHere: "macOS 27.3 outside Steam: wineboot, 32-bit and 64-bit cmd, msync (2026-12-12)",
            notes: "Whisky's README asks for Apple silicon and Sequoia 15.0 or later. It names no newest macOS; the upper bound is Rosetta 2's, which runs this Wine.",
            source: "frankea/Whisky README, release v4.8.11 (2026-12-05); Rosetta 2 ends in macOS 28 (see rosetta)", checked: "2026-12-13")),
        ("metalsharp-11.12", MacOSSupportEntry(
            name: "MetalSharp Wine 11.12", minimum: MacOSVersion(15), supportedThrough: nil,
            limits: [MacOSLimit(from: MacOSVersion(26, 4), message: String(localized: "Before macOS 26.4, 32-bit Windows programs do not run."))],
            notes: "Native arm64 Wine with FEX, no Rosetta. The README at tag v11.12 asks for macOS 15 and, for 32-bit Windows programs, macOS 26.4. It names no newest macOS.",
            source: "metalsharp/MetalSharp-Wine README at v11.12; LSMinimumSystemVersion 15.0 and minos 15.0 read from the installed 11.12 app (2026-12-13)",
            checked: "2026-12-13")),

        // MARK: Translators
        ("rosetta", MacOSSupportEntry(
            name: "Rosetta 2", minimum: nil, supportedThrough: 27,
            notes: "Full Rosetta 2 stays through macOS 27; from macOS 28 only a limited version remains for older games that use Intel frameworks. Every Rosetta tool (CrossOver, Highball, Whisky) and x87sidecar depend on it.",
            source: "Apple, \"About the Rosetta Translation Environment\", as reported by MacRumors (2025-06-10) and the CodeWeavers blog (2026-06-11)",
            checked: "2026-12-13")),
        ("aarchx", MacOSSupportEntry(
            name: "AArchX", minimum: MacOSVersion(26), supportedThrough: 27,
            testedHere: "macOS 27.3, native mode: wineboot, 32-bit and 64-bit cmd (2026-12-04)",
            notes: "The README says macOS 26 or 27. The app's Info.plist says 12.0 and its API databases are for macOS 26.5, so the README is taken as the stricter statement.",
            source: "mont127/AArchX README, release v1.0.7 (2026-12-13)", checked: "2026-12-13")),

        // MARK: Add-ons
        ("x87sidecar", MacOSSupportEntry(
            name: "x87sidecar", minimum: nil, supportedThrough: 27,
            notes: "Hooks Rosetta 2, so it ends with it. Its CI runs on macOS 15, 26 and 27; it names no minimum. It checks the installed Rosetta at start-up and falls back to stock Rosetta when it cannot hook it.",
            source: "athei/x87sidecar README, \"Compatibility and correctness\" (2026-12-13)", checked: "2026-12-13")),
        ("moltenvk", MacOSSupportEntry(
            name: "MoltenVK", minimum: MacOSVersion(12), supportedThrough: nil,
            notes: "v1.4.2 raised its minimum target to macOS 12. Khronos now recommends KosmicKrisp on Apple silicon. No newest macOS is named.",
            source: "KhronosGroup/MoltenVK release notes v1.4.2 (2026-07-24); minos 12.0 of libMoltenVK.dylib read with vtool (2026-12-13)",
            checked: "2026-12-13")),
        ("kosmickrisp", MacOSSupportEntry(
            name: "KosmicKrisp", minimum: MacOSVersion(26), supportedThrough: nil,
            testedHere: "macOS 27.3: swapchain under Whisky Wine (2026-12-12)",
            notes: "Mesa's driver sits on Metal 4. The built dylib is marked for macOS 15, but the driver itself needs Metal 4. Mesa tests it on macOS 26 and 27; M1 and M2 on 26 have more problems.",
            source: "Mesa documentation, KosmicKrisp page (docs.mesa3d.org/drivers/kosmickrisp.html, 2026-12-13)", checked: "2026-12-13")),
        ("dxvk", MacOSSupportEntry(
            name: "DXVK", minimum: MacOSVersion(26), supportedThrough: nil,
            notes: "DXVK's own README names no macOS. The 26 is KosmicKrisp's: this add-on is only used with KosmicKrisp (ForkAddons), so it is taken from there.",
            source: "Derived from KosmicKrisp (Mesa documentation); doitsujin/dxvk README names no macOS (2026-12-13)", checked: "2026-12-13")),
        ("metalstream", MacOSSupportEntry(
            name: "MetalStream", minimum: MacOSVersion(26), supportedThrough: nil,
            notes: "Frame generation goes through Apple's MetalFX frame interpolator (MTLFXFrameInterpolator, macOS 26.0 and later) in D3DMetal 4 or later. The README lists GPTK 4.0 on macOS 26 or later as the tested setup.",
            source: "DuolaD/MetalStream README (release 26.10.23); Apple Developer documentation for MTLFXFrameInterpolator (2026-12-13)",
            checked: "2026-12-13")),
        ("d3dmetal", MacOSSupportEntry(
            name: "D3DMetal (Game Porting Toolkit)", minimum: MacOSVersion(14), supportedThrough: nil,
            notes: "14 is for Game Porting Toolkit 3.x. Apple's page names no minimum for any version. 4.0 beta 3 as bundled by Highball r26 and r28 needs macOS 27 (their entries). Frame generation needs 4.0 and macOS 26 (see metalstream).",
            source: "Gcenx/game-porting-toolkit README, release Game-Porting-Toolkit-3.0-3 (2026-03-03); Highball manifests r26 and r28 (2026-12-13)",
            checked: "2026-12-13")),
    ]
}
