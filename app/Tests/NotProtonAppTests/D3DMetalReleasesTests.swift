// Tests for the older Game Porting Toolkit releases in the D3DMetal version question. If these fail: a link left
// Apple's download server or is no disk image, the list lost its newest-first order, the Highball mark points at
// the wrong version, or a direct link's sign-in redirect is no longer caught. [Claude Opus 5.5, 2026-12-12]

import Foundation
import Testing

@testable import NotProtonApp

@Suite("D3DMetal older releases")
struct D3DMetalReleasesTests {

    @Test("Every release is an https disk image on Apple's download server, newest first, once each")
    func links() {
        let releases = D3DMetalReleases.all
        #expect(!releases.isEmpty)
        #expect(Set(releases.map(\.version)).count == releases.count)
        for release in releases {
            #expect(release.url.scheme == "https", "\(release.url)")
            #expect(release.url.host() == "download.developer.apple.com", "\(release.url)")
            #expect(release.url.path().hasPrefix("/Developer_Tools/"), "\(release.url)")
            #expect(release.url.pathExtension == "dmg", "\(release.url)")
            #expect(release.url.lastPathComponent.contains(release.version), "\(release.url) is not \(release.version)")
        }
        let numbers = releases.map { $0.version.split(separator: ".").compactMap { Int($0) } }
        #expect(numbers == numbers.sorted { $0.lexicographicallyPrecedes($1) }.reversed())
    }

    @Test("Without engines, only the 3.x release is marked as Highball's")
    func defaultMark() {
        let majors = D3DMetalReleases.highballMajors(engines: [])
        #expect(majors == [3])
        let marked = D3DMetalReleases.all.filter { D3DMetalReleases.matchesHighball($0, majors: majors) }
        #expect(marked.map(\.version) == ["3.0"])
        #expect(D3DMetalReleases.label(marked[0], majors: majors).contains("Highball"))
        #expect(!D3DMetalReleases.label(D3DMetalReleases.all.last!, majors: majors).contains("Highball"))
    }

    @Test("An installed engine's own D3DMetal decides the mark")
    func engineMark() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "releases-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let resources = directory.appending(path: "frameworks/renderer/d3dmetal/external/D3DMetal.framework/Versions/A/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": "2.1"], format: .xml, options: 0)
        try info.write(to: resources.appending(path: "Info.plist"))
        let engine = HighballEngine(id: "x64-fake-r1", directory: directory, displayName: "Fake", support: .unsupported)
        #expect(D3DMetalReleases.highballMajors(engines: [engine]) == [2])
    }

    @Test("Apple's unsigned redirect is caught, other addresses are not")
    func signInRedirect() {
        #expect(D3DMetalReleases.isSignInRedirect(URL(string: "https://developer.apple.com/unauthorized/")))
        #expect(!D3DMetalReleases.isSignInRedirect(URL(string: "https://developer.apple.com/download/all/?q=x")))
        #expect(!D3DMetalReleases.isSignInRedirect(URL(string: "https://example.com/unauthorized/")))
        #expect(!D3DMetalReleases.isSignInRedirect(nil))
    }
}
