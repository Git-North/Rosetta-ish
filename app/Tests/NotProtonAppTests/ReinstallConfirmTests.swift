// Tests for the Reinstall question. If these fail, a Reinstall can start (and download gigabytes) before the
// user said yes, Cancel can start it, or the words promise something the button does not do.
// [Claude Sonnet 5.5, 2026-12-23]

import AppKit
import Foundation
import SwiftUI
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

    // Breaks if closing the alert swallows the click on Reinstall, or lets it start twice. SwiftUI may close the
    // alert before or after the button's action. [Claude Opus 5.6, 2026-12-23]
    @Test("The answered question starts once, also when the alert closed first")
    func closedFirst() throws {
        let gate = ReinstallGate()
        var started = 0
        gate.ask(ReinstallText.rosettaish()) { started += 1 }
        let request = try #require(gate.pending)
        gate.cancel()
        gate.confirm(request)
        gate.confirm(request)
        #expect(started == 1 && gate.pending == nil)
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

    // The rule the views rely on: a Reinstall asks and starts nothing, everything else starts at once.
    @Test("press starts at once when it need not ask, and only asks when it must")
    func press() {
        let gate = ReinstallGate()
        var started = 0
        gate.press(asks: false, prompt: ReinstallText.rosettaish()) { started += 1 }
        #expect(started == 1 && gate.pending == nil)
        gate.press(asks: true, prompt: ReinstallText.rosettaish()) { started += 1 }
        #expect(started == 1 && gate.pending != nil)
        gate.confirm()
        #expect(started == 2)
        // The question's words are built only when it is asked
        var built = 0
        gate.press(asks: false, prompt: { built += 1; return ReinstallText.rosettaish() }()) { }
        #expect(built == 0)
    }

    @Test("A row's button: the first Download, Set Up and Repair start at once, a Reinstall asks and starts nothing")
    func rowActions() {
        let gate = ReinstallGate()
        var started = 0
        let first = gate.action(label: "Download", isProminent: true, isEnabled: true, asks: false,
                                prompt: { ReinstallText.whisky(version: "1") }) { started += 1 }
        #expect(first.label == "Download" && first.isProminent && first.isEnabled)
        first.perform()
        #expect(started == 1 && gate.pending == nil)

        let again = gate.action(label: "Reinstall", help: "h", isEnabled: false, asks: true,
                                prompt: { ReinstallText.metalSharp(version: "11.12") }) { started += 1 }
        #expect(again.help == "h" && !again.isEnabled && !again.isProminent)
        again.perform()
        #expect(started == 1)
        #expect(gate.pending?.prompt.title.contains("11.12") == true)
        gate.cancel()
        again.perform()
        gate.confirm()
        #expect(started == 2)
    }

    @Test("The two download questions name their own release, size and space")
    func releases() {
        let metal = ReinstallText.metalSharp(version: "11.12")
        let whisky = ReinstallText.whisky(version: "11.19")
        #expect(metal.title.contains("MetalSharp") && metal.title.contains("11.12"))
        #expect(whisky.title.contains("Whisky") && whisky.title.contains("11.19"))
        #expect(metal.message.contains(MetalSharpInstaller.release.bytes.formatted(.byteCount(style: .file))))
        #expect(whisky.message.contains(WhiskyInstaller.diskNeeded.formatted(.byteCount(style: .file))))
        #expect(metal.button == whisky.button)
    }

    // Builds the modifier's view with no window, so its body runs and nothing can appear on screen. What only runs
    // on a real click (the alert's buttons) is not covered. [Claude Sonnet 5.5, 2026-12-23]
    @Test("The question's view builds with and without a pending question")
    func modifierBuilds() {
        let gate = ReinstallGate()
        let idle = NSHostingView(rootView: Text("row").reinstallConfirmation(gate))
        #expect(idle.fittingSize.width > 0)
        gate.ask(ReinstallText.rosettaish()) { }
        let asking = NSHostingView(rootView: Text("row").reinstallConfirmation(gate))
        #expect(asking.fittingSize.width > 0)
        #expect(asking.window == nil)
        #expect(gate.pending != nil)
    }
}
