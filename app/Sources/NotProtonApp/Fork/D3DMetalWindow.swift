// The page that gets D3DMetal from Apple (shown inside the main window since the Parchment layout; it was its
// own window before, which the user did not want [Claude Opus 5.5, 2026-12-12]): Apple's developer downloads page in a WKWebView, where the user
// signs in with their own Apple ID and accepts Apple's terms, a catch for the disk image the page offers, and
// then D3DMetalStore's import. Also a picker for an image they already have. Everything stays in the app.
// Why a plain, non-persistent web view first: nothing the user types is kept, and nothing is read from the page
// but the download it offers. "Trouble signing in?" switches to Safari's identity and a saved session, in
// case Apple's sign-in refuses a plain web view. The app never sees the Apple ID, password or code.
// Hook: the Status screen's D3DMetal rows (D3DMetalRows, below, shown by ForkAddonsSection), which open the page
// in the main window through ParchmentNav.
// [Claude Sonnet 5.5, 2026-12-12]

import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor
@Observable
final class D3DMetalDownload: NSObject {

    enum Phase: Equatable {
        // Which Game Porting Toolkit to get, asked before Apple's page opens [Claude Opus 5.5, 2026-12-12]
        case choosing
        case browsing
        case downloading(name: String, fraction: Double)
        case inspecting(name: String)
        case confirming(D3DMetalImporter.Inspection)
        case importing
        case done([String])
        case failed(String)
    }

    enum Identity { case plain, safariSaved }

    static let page = URL(string: "https://developer.apple.com/download/all/?q=Game%20Porting%20Toolkit")!
    // A fixed identifier so the saved session is the same one every time and can be forgotten
    static let sessionID = UUID(uuidString: "6F0C8D1E-3B7A-4C52-9E41-D3D3A1E0B7C4")!
    static let safariName = "Version/18.2 Safari/605.1.15"

    private(set) var phase: Phase = .browsing
    private(set) var identity: Identity = .plain
    private(set) var webView: WKWebView
    private(set) var generation = 0
    private(set) var host = ""

    private var image: URL?
    private var imageIsTemporary = false
    private var progressObservation: NSKeyValueObservation?

    // One model while the app runs, shown in the main window. Why shared: the page is a view of the window now,
    // and a sign-in in progress should survive switching tabs. [Claude Opus 5.5, 2026-12-12]
    static let shared = D3DMetalDownload()

    override init() {
        webView = D3DMetalDownload.makeWebView(.plain)
        super.init()
        attach()
    }

    // Leaving the page: drops an image waiting for the licence, and starts over on Apple's page next time after
    // a finished or failed import. What the window's close used to do. [Claude Opus 5.5, 2026-12-12]
    func leave() {
        switch phase {
        case .confirming: decline()
        case .done, .failed: discardImage(); phase = .browsing
        default: break
        }
    }

    private static func makeWebView(_ identity: Identity) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        switch identity {
        case .plain:
            configuration.websiteDataStore = .nonPersistent()
        case .safariSaved:
            configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: sessionID)
            configuration.applicationNameForUserAgent = safariName
        }
        return WKWebView(frame: .zero, configuration: configuration)
    }

    private func attach() {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    func load() {
        phase = .browsing
        request = nil
        webView.load(URLRequest(url: Self.page))
    }

    // An older release picked in the version question, until its download starts: still asking, turned away for
    // want of a sign-in, or answered with a page instead of a file. [Claude Opus 5.5, 2026-12-12]
    enum Request: Equatable {
        case asking(D3DMetalRelease)
        case signIn(D3DMetalRelease)
        case notServed(D3DMetalRelease)
    }
    private(set) var request: Request?

    // "Get D3DMetal from Apple…" asks for the version first; the user's own words: "the version for d3d should be
    // asked when pressed get d3dmetal from apple is pressed". A download or an import that runs is left alone.
    // [Claude Opus 5.5, 2026-12-12]
    func askVersion() {
        switch phase {
        case .downloading, .inspecting, .importing: return
        case .confirming: decline()
        default: discardImage()
        }
        request = nil
        phase = .choosing
    }

    // The choice from askVersion: nil is the newest, which Apple's downloads page lists first; else an older
    // release's own link. [Claude Opus 5.5, 2026-12-12]
    func start(_ release: D3DMetalRelease?) {
        if let release { get(release) } else { load() }
    }

    // Starts Apple's own download of an older release in the same web view; the usual download catch takes over.
    // Why a direct link: Apple serves it to a signed-in session, which is how MacPorts tells people to fetch it.
    // [Claude Opus 5.5, 2026-12-12]
    func get(_ release: D3DMetalRelease) {
        discardImage()
        phase = .browsing
        request = .asking(release)
        webView.load(URLRequest(url: release.url))
    }

    /// A new web view with Safari's identity and a session that outlives the window, for a sign-in that a plain one cannot finish.
    func useSavedSafariSession() {
        identity = .safariSaved
        webView = Self.makeWebView(.safariSaved)
        generation += 1
        attach()
        load()
    }

    func forgetSavedSession() async {
        try? await WKWebsiteDataStore.remove(forIdentifier: Self.sessionID)
        identity = .plain
        webView = Self.makeWebView(.plain)
        generation += 1
        attach()
        load()
    }

    // MARK: From an image to a copy

    func choose() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose the Game Porting Toolkit disk image")
        panel.allowedContentTypes = [.diskImage]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        process(url, temporary: false)
    }

    func process(_ url: URL, temporary: Bool) {
        image = url
        imageIsTemporary = temporary
        phase = .inspecting(name: url.lastPathComponent)
        Task {
            do {
                let inspection = try await Task.detached { try D3DMetalImporter.inspect(image: url) }.value
                phase = .confirming(inspection)
            } catch {
                phase = .failed(error.localizedDescription)
                discardImage()
            }
        }
    }

    func accept() {
        guard let url = image else { return }
        phase = .importing
        Task {
            do {
                let notes = try await Task.detached { () -> [String] in
                    // First, as the import takes the place of a copy an older app version did not keep [Claude Opus 5.6, 2026-12-23]
                    try D3DMetalStore.keepInLibrary()
                    try D3DMetalImporter.importImage(url)
                    // Kept under its version too, for the version menu [Claude Opus 5.5, 2026-12-12]
                    try? D3DMetalStore.keepInLibrary()
                    return D3DMetalStore.shareEverywhere()
                }.value
                phase = .done(notes)
                NotificationCenter.default.post(name: .d3dMetalImported, object: nil)
            } catch {
                phase = .failed(error.localizedDescription)
            }
            discardImage()
        }
    }

    func decline() {
        discardImage()
        phase = .browsing
    }

    func discardImage() {
        if imageIsTemporary, let image { try? FileManager.default.removeItem(at: image.deletingLastPathComponent()) }
        image = nil
        imageIsTemporary = false
    }

    private func isDiskImage(_ response: WKNavigationResponse) -> Bool {
        if response.response.url?.pathExtension.lowercased() == "dmg" { return true }
        if let http = response.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased(), disposition.contains("attachment") {
            return true
        }
        return !response.canShowMIMEType
    }
}

extension Notification.Name {
    static let d3dMetalImported = Notification.Name("RosettaIshD3DMetalImported")
}

extension D3DMetalDownload: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.shouldPerformDownload ? .download : .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        isDiskImage(navigationResponse) ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        host = webView.url?.host() ?? ""
        // An older release asked for before signing in: back to Apple's page to sign in, then pick it again
        // [Claude Opus 5.5, 2026-12-12]
        // A page instead of the file otherwise: Apple may no longer offer it. [Claude Opus 5.5, 2026-12-12]
        guard case .asking(let release) = request else { return }
        if D3DMetalReleases.isSignInRedirect(webView.url) {
            request = .signIn(release)
            webView.load(URLRequest(url: Self.page))
        } else {
            request = .notServed(release)
        }
    }

    // A link that opens a new window (Apple's sign-in does this) loads in the same view
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "d3dmetal-download-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (suggestedFilename as NSString).lastPathComponent
        let destination = folder.appending(path: name.isEmpty ? "download.dmg" : name)
        image = destination
        imageIsTemporary = true
        request = nil
        phase = .downloading(name: name, fraction: 0)
        progressObservation = download.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                guard let self, case .downloading(let name, _) = self.phase else { return }
                self.phase = .downloading(name: name, fraction: fraction)
            }
        }
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        progressObservation = nil
        guard let url = image else { return }
        guard url.pathExtension.lowercased() == "dmg" else {
            phase = .failed(String(localized: "Apple sent \(url.lastPathComponent), which is not a disk image. Pick the Game Porting Toolkit one."))
            discardImage()
            return
        }
        process(url, temporary: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        progressObservation = nil
        phase = .failed(String(localized: "The download failed: \(error.localizedDescription)"))
        discardImage()
    }
}

private struct AppleWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

struct D3DMetalWindowView: View {
    @Bindable var model: D3DMetalDownload
    // Back to the add-on's details in the main window [Claude Opus 5.5, 2026-12-12]
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Parchment.ink).frame(height: 1)
            content
        }
        .task { if model.webView.url == nil, model.phase == .browsing { model.load() } }
    }

    // Buttons on one line, the headline under them at full width. Why: beside four buttons it was cut after two
    // lines, which hid the sign-in hint for an older version. [Claude Opus 5.5, 2026-12-12]
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            buttons
            Text(headline).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Back") { close() }
            Spacer()
            // After Apple asked for a sign-in, or sent a page instead of the file: try the same version again,
            // or pick another [Claude Opus 5.5, 2026-12-12]
            if model.phase == .browsing, case .signIn(let release) = model.request {
                Button("Get D3DMetal \(release.version)") { model.get(release) }
            }
            if model.phase == .browsing, case .notServed = model.request {
                Button("Pick another version") { model.askVersion() }
            }
            Button("Choose a .dmg I already downloaded…") { model.choose() }
            Menu("Trouble signing in?") {
                Button("Use Safari's identity and keep the sign-in for next time") { model.useSavedSafariSession() }
                    .disabled(model.identity == .safariSaved)
                Button("Forget the saved sign-in") { Task { await model.forgetSavedSession() } }
                    .disabled(model.identity == .plain)
            }
            .fixedSize()
        }
    }

    // Highball's major versions for the chooser's mark; 3 until the engines are looked at. The chooser's pick:
    // nil is the newest. [Claude Opus 5.5, 2026-12-12]
    @State private var highballMajors: Set<Int> = [D3DMetalReleases.highballDefaultMajor]
    @State private var choice: D3DMetalRelease?

    // What happened to an older release picked in the version question [Claude Opus 5.5, 2026-12-12]
    private func requestLine(_ request: D3DMetalDownload.Request) -> String {
        switch request {
        case .asking(let release):
            String(localized: "Asking Apple for D3DMetal \(release.version)…")
        case .signIn(let release):
            String(localized: "Apple needs you signed in first. Sign in here, then press “Get D3DMetal \(release.version)”.")
        case .notServed(let release):
            String(localized: "Apple did not send D3DMetal \(release.version); it may no longer offer it. Pick another version.")
        }
    }

    private var headline: String {
        switch model.phase {
        case .choosing:
            String(localized: "Which Game Porting Toolkit version? Apple's page opens next, where you sign in with your own Apple ID. Rosetta-ish never sees what you type.")
        case .browsing where model.request != nil:
            requestLine(model.request!)
        case .browsing, .downloading:
            String(localized: "Sign in with your Apple ID, accept Apple's terms, and download the newest “Game Porting Toolkit” disk image. Rosetta-ish never sees what you type.")
        case .inspecting(let name): String(localized: "Checking \(name)…")
        case .confirming: String(localized: "Read Apple's licence, then accept to import.")
        case .importing: String(localized: "Importing…")
        case .done: String(localized: "Done.")
        case .failed: String(localized: "That did not work.")
        }
    }

    // The version question: the newest (preselected) and the confirmed older releases, Highball's marked.
    // Flat squares as the Parchment rows use. [Claude Opus 5.5, 2026-12-12]
    private var chooser: some View {
        VStack(alignment: .leading, spacing: 8) {
            versionOption(nil, label: String(localized: "Newest (Apple lists it first)"),
                          note: String(localized: "Whisky Wine uses any version, and you pick which. Highball engines take the newest import made for them, marked below. You can import both."))
            ForEach(D3DMetalReleases.all) { release in
                versionOption(release, label: D3DMetalReleases.label(release, majors: highballMajors), note: nil)
            }
            Spacer()
            HStack {
                Button("Back", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Continue to Apple") { model.start(choice) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .task { highballMajors = await Task.detached { D3DMetalReleases.highballMajors() }.value }
    }

    private func versionOption(_ release: D3DMetalRelease?, label: String, note: String?) -> some View {
        Button { choice = release } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                ParchmentSquare(filled: choice == release)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(choice == release ? .isSelected : [])
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .choosing:
            chooser
        case .browsing, .downloading:
            ZStack(alignment: .bottom) {
                AppleWebView(webView: model.webView).id(model.generation)
                if case .downloading(let name, let fraction) = model.phase {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Downloading \(name)").font(.callout)
                        ProgressView(value: fraction)
                    }
                    .padding(12)
                    .background(Parchment.lightPaper)
                    .overlay(Rectangle().stroke(Parchment.ink, lineWidth: 1))
                    .padding(12)
                }
            }
        case .inspecting, .importing:
            VStack { Spacer(); ProgressView(); Spacer() }.frame(maxWidth: .infinity)
        case .confirming(let inspection):
            VStack(alignment: .leading, spacing: 10) {
                Text("D3DMetal \(inspection.version) from \(inspection.imageName)").font(.headline)
                Text("The files are signed by Apple. Rosetta-ish copies them once into its own folder and gives each engine a clone; it does not change them.")
                    .foregroundStyle(.secondary)
                Text("Apple's licence, from the image").font(.subheadline.weight(.semibold))
                ScrollView {
                    Text(inspection.licence.isEmpty
                         ? String(localized: "The image carries no licence text. The terms you accepted on Apple's download page apply.")
                         : inspection.licence)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .parchmentPaper()
                HStack {
                    Button("Cancel", role: .cancel) { model.decline() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Accept and Import") { model.accept() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
        case .done(let notes):
            VStack(alignment: .leading, spacing: 8) {
                Text("D3DMetal is imported.").font(.headline)
                ForEach(notes, id: \.self) { Text($0).foregroundStyle(.secondary) }
                Spacer()
                HStack { Spacer(); Button("Close") { close() }.keyboardShortcut(.defaultAction) }
            }
            .padding(20)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).textSelection(.enabled)
                Spacer()
                HStack { Spacer(); Button("Back to Apple's page") { model.load() }.keyboardShortcut(.defaultAction) }
            }
            .padding(20)
        }
    }
}

// Opens Apple's page in the main window (Add-ons, D3DMetal), optionally starting with the file picker. Same
// entry point the add-on rows always used; it opened a separate window before. [Claude Opus 5.5, 2026-12-12]
@MainActor
enum D3DMetalWindow {
    // Asks for the version first; the file picker opens over that question, so cancelling it leaves the
    // question on screen. [Claude Opus 5.5, 2026-12-12]
    static func show(choosingFile: Bool = false) {
        ParchmentNav.shared.openAppleDownload()
        D3DMetalDownload.shared.askVersion()
        if choosingFile { D3DMetalDownload.shared.choose() }
    }
}

// What the Status screen shows about the imported copy and how to get one. Shown by ForkAddonsSection.
struct D3DMetalRows: View {
    @Environment(SystemStatus.self) private var status
    @State private var revision = 0
    @State private var usage: [String] = [] // which version each program uses [Claude Opus 5.6, 2026-12-23]

    var body: some View {
        let _ = revision
        let source = D3DMetalStore.isComplete() ? D3DMetalStore.source() : nil
        StatusRow(
            title: String(localized: "D3DMetal (from Apple)"),
            value: source.map {
                String(localized: "Whisky Wine uses D3DMetal \($0.version) from \($0.dmg), through its Graphics choice. Each Highball engine uses the newest import made for it.")
            } ?? String(localized: "Not imported. Apple's DirectX 12 translator, which Rosetta-ish cannot bundle: you download it from Apple with your Apple ID, right here in the app, and accept Apple's licence."),
            tone: source == nil ? .info : .ok,
            secondaryAction: StatusAction(label: String(localized: "Choose a .dmg…")) { D3DMetalWindow.show(choosingFile: true) },
            action: StatusAction(
                label: source == nil ? String(localized: "Get D3DMetal from Apple…") : String(localized: "Get another version…"),
                isProminent: false
            ) { D3DMetalWindow.show() }
        )
        .onReceive(NotificationCenter.default.publisher(for: .d3dMetalImported)) { _ in revision += 1 }
        // A copy imported before versions were kept gets listed once. Why on this row: the version row is empty in
        // that very case, and an empty view may never start its task. Then the versions in use are read, off the main
        // thread, as finding the engines reads their files. [Claude Opus 5.6, 2026-12-23]
        .task(id: revision) {
            if D3DMetalStore.versions().isEmpty, D3DMetalStore.isComplete() {
                _ = try? await Task.detached { try D3DMetalStore.keepInLibrary() }.value
            }
            usage = await Task.detached { D3DMetalStore.usage() }.value
        }
        MacOSWarningRow(key: "d3dmetal") // macOS range, Fork/MacOSSupport.swift [Claude Sonnet 5.5, 2026-12-13]
        versionRow(current: source?.version)
    }

    // The version menu: every imported Game Porting Toolkit version, and which one Whisky uses. Below it, what each
    // program really uses, as Highball's version is not picked here. [Claude Opus 5.6, 2026-12-23]
    @ViewBuilder
    private func versionRow(current: String?) -> some View {
        let kept = D3DMetalStore.versions()
        if !kept.isEmpty {
            StatusRow(
                title: String(localized: "Version for Whisky Wine"),
                value: kept.count > 1
                    ? String(localized: "Pick another imported version for Whisky Wine. Highball engines don't change with it: each uses the newest import made for it.")
                    : String(localized: "Import another version from Apple or a .dmg to choose between them here."),
                detail: usage.isEmpty ? nil : usage.joined(separator: "\n"),
                menu: kept.map { version in
                    StatusAction(
                        label: version.version == current
                            ? String(localized: "D3DMetal \(version.version) (in use)")
                            : String(localized: "D3DMetal \(version.version)"),
                        help: version.dmg,
                        isEnabled: status.canInstall && version.version != current
                    ) {
                        Task {
                            await status.useD3DMetal(version: version.version)
                            revision += 1
                        }
                    }
                },
                menuLabel: current.map { String(localized: "D3DMetal \($0)") } ?? String(localized: "Pick a version")
            )
        }
    }
}

extension SystemStatus {
    // Makes a kept D3DMetal version the one Whisky uses and shares again, as an import does.
    // Under the installation lock like the other steps that change engines. [Claude Opus 5.5, 2026-12-12]
    func useD3DMetal(version: String) async {
        await perform(from: D3DMetalStore.step) { progress in
            progress(String(localized: "Switching to D3DMetal \(version)…"))
            let lock = try DeploymentContent.acquireInstallationLock()
            defer { lock.release() }
            let notes = try await Task.detached { () -> [String] in
                try D3DMetalStore.use(version: version)
                return D3DMetalStore.shareEverywhere()
            }.value
            NotificationCenter.default.post(name: .d3dMetalImported, object: nil)
            return ([String(localized: "Whisky Wine uses D3DMetal \(version).")] + notes).joined(separator: " ")
        }
    }
}
