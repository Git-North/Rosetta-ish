// Tests for the Reinstall question. If these fail, a Reinstall can start (and download gigabytes) before the
// user said yes, Cancel can start it, or the words promise something the button does not do.
// [Claude Sonnet 5.5, 2026-12-23]

import Foundation
import Testing

@testable import NotProtonApp

@MainActor
@Suite("Reinstall asks first")
struct ReinstallConfirmTests {

    @Test("Asking starts nothing; Yes starts it once; a second Yes does nothing")
    func yes() {
        let gate = ReinstallGate()
        var started = 0
        gate.ask(ReinstallText.highball(name: "H")) { started += 1 }
        #expect(started == 0)
        #expect(gate.pending != nil)
        gate.confirm()
        #expect(started == 1)
        #expect(gate.pending == nil)
        gate.confirm()
        #expect(started == 1)
    }

    @Test("Cancel starts nothing and clears the question")
    func cancel() {
        let gate = ReinstallGate()
        var started = 0
        gate.ask(ReinstallText.rosettaish()) { started += 1 }
        gate.cancel()
        gate.confirm()
        #expect(started == 0)
        #expect(gate.pending == nil)
    }

    @Test("A new question replaces an unanswered one, and only the new one can start")
    func replaced() {
        let gate = ReinstallGate()
        var first = 0, second = 0
        gate.ask(ReinstallText.rosettaish()) { first += 1 }
        gate.ask(ReinstallText.rosettaish()) { second += 1 }
        gate.confirm()
        #expect(first == 0 && second == 1)
    }

    @Test("A download question names the size and the free space it needs; a local copy says nothing is downloaded")
    func words() {
        let download = ReinstallText.download(name: "MetalSharp Wine 11.12", bytes: 1_508_692_035, needs: 5_000_000_000)
        #expect(download.message.contains(1_508_692_035.formatted(.byteCount(style: .file))))
        #expect(download.message.contains(5_000_000_000.formatted(.byteCount(style: .file))))
        #expect(download.message.contains("GitHub"))
        #expect(download.title.contains("MetalSharp Wine 11.12"))
        for local in [ReinstallText.rosettaish(), ReinstallText.highball(name: "H"), ReinstallText.crossOver(name: "C")] {
            #expect(local.message.contains("Nothing is downloaded"))
            #expect(!local.message.contains("GitHub"))
        }
    }

    @Test("Every question says games and saves stay, and the Rosetta-ish one says it already looks installed")
    func staysAndWarns() {
        let all = [ReinstallText.rosettaish(), ReinstallText.highball(name: "H"), ReinstallText.crossOver(name: "C"),
                   ReinstallText.download(name: "W", bytes: 1, needs: 1)]
        for prompt in all { #expect(prompt.message.contains("Your games and saves stay.")) }
        #expect(ReinstallText.rosettaish().message.contains("already looks installed"))
    }

    // The pinned releases are the sizes the sections show; a zero here would print "Zero KB" in the question.
    @Test("The two downloads have real sizes and space needs")
    func sizes() {
        #expect(MetalSharpInstaller.release.bytes > 0 && MetalSharpInstaller.diskNeeded > MetalSharpInstaller.release.bytes)
        #expect(WhiskyInstaller.release.bytes > 0 && WhiskyInstaller.diskNeeded > WhiskyInstaller.release.bytes)
    }
}
