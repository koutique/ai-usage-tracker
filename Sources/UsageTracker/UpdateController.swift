import AppKit
import SwiftUI
import UsageCore

@MainActor
final class UpdateController: ObservableObject {
    private let store: TrackerStore
    private let current: ReleaseVersion?
    private let installer = UpdateInstaller(bundle: Bundle.main.bundleURL.resolvingSymlinksInPath())
    private let session: URLSession
    private var automaticCheck: Task<Void, Never>?
    private var timer: Timer?
    private var window: NSWindow?
    private var lastOffered: ReleaseVersion?
    private var isAutomaticCheck = false

    @Published private(set) var release: GitHubRelease?
    @Published private(set) var checking = false
    @Published private(set) var installing = false
    @Published private(set) var status: String?

    var versionLabel: String { current.map(String.init(describing:)) ?? "Development build" }
    var usesInstaller: Bool { !installer.canReplaceBundle }

    init(store: TrackerStore) {
        self.store = store
        current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(ReleaseVersion.init)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        session = URLSession(configuration: configuration, delegate: ReleaseRedirects(), delegateQueue: nil)
    }

    func start() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            self?.check()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 43_200, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
    }

    func setAutomaticChecks(_ enabled: Bool) {
        store.setAutomaticUpdateChecks(enabled)
        if enabled { check() }
        else if isAutomaticCheck { automaticCheck?.cancel() }
    }

    func setAutomaticInstallation(_ enabled: Bool) {
        store.setAutomaticUpdateInstallation(enabled)
        if enabled, store.automaticUpdateChecks { check() }
    }

    func check(manual: Bool = false) {
        guard let current, !checking, !installing, manual || store.automaticUpdateChecks else { return }
        checking = true
        isAutomaticCheck = !manual
        status = "Checking GitHub Releases…"
        automaticCheck = Task {
            defer { checking = false; isAutomaticCheck = false; automaticCheck = nil }
            do {
                var request = URLRequest(url: GitHubRelease.latestURL, cachePolicy: .reloadIgnoringLocalCacheData)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
                let (data, response) = try await session.data(for: request)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.url == GitHubRelease.latestURL else { throw ReleaseError.unavailable }
                release = try GitHubRelease.newerRelease(in: data, current: current)
                guard let release else { status = "You’re up to date."; return }
                status = nil
                if !manual, store.automaticUpdateInstallation, !usesInstaller, store.signingIn.isEmpty {
                    install(release, automatically: true)
                } else if manual || lastOffered != release.version {
                    lastOffered = release.version
                    showRelease()
                }
            } catch {
                if Task.isCancelled { status = nil }
                else { status = error.localizedDescription }
            }
        }
    }

    func showRelease() {
        guard release != nil else { return }
        if window == nil {
            let panel = NSWindow(contentViewController: NSHostingController(rootView: UpdateView(updates: self)))
            panel.title = "AI Usage Tracker Update"
            panel.styleMask = [.titled, .closable, .fullSizeContentView]
            panel.isReleasedWhenClosed = false
            panel.center()
            window = panel
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func closeRelease() { window?.orderOut(nil) }

    func install(_ release: GitHubRelease, automatically: Bool = false) {
        guard !installing else { return }
        guard store.signingIn.isEmpty else {
            status = "Finish signing in before restarting the tracker."
            return
        }
        let canReplace = !usesInstaller
        guard let asset = canReplace ? release.archive : release.installer else {
            status = "This release has no verified installer package for this location."
            return
        }
        installing = true
        status = "Downloading AI Usage Tracker \(release.version)…"
        Task {
            defer { installing = false }
            do {
                let (file, response) = try await session.download(from: asset.url)
                defer { try? FileManager.default.removeItem(at: file) }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw ReleaseError.download }
                status = "Verifying the download…"
                if canReplace {
                    let installer = installer
                    let prepared = try await Task.detached(priority: .utility) {
                        try installer.prepare(file, asset: asset, version: release.version)
                    }.value
                    guard !automatically || (store.automaticUpdateChecks && store.automaticUpdateInstallation) else {
                        try? FileManager.default.removeItem(at: prepared.deletingLastPathComponent())
                        status = nil
                        return
                    }
                    if !store.signingIn.isEmpty {
                        try? FileManager.default.removeItem(at: prepared.deletingLastPathComponent())
                        throw ReleaseError.install("Finish signing in before restarting the tracker.")
                    }
                    try installer.install(prepared)
                    NSApplication.shared.terminate(nil)
                } else {
                    let package = try await Task.detached(priority: .utility) {
                        try asset.verify(file: file)
                        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                        let destination = folder.appendingPathComponent("AI Usage Tracker Installer.pkg")
                        try FileManager.default.moveItem(at: file, to: destination)
                        return destination
                    }.value
                    guard NSWorkspace.shared.open(package) else {
                        throw ReleaseError.install("macOS couldn’t open the installer. Open the release page to install manually.")
                    }
                    status = "Complete the installation in macOS Installer. The tracker will restart when it finishes."
                }
            } catch {
                status = error.localizedDescription
                showRelease()
            }
        }
    }
}

private final class ReleaseRedirects: NSObject, URLSessionTaskDelegate {
    private let hosts: Set<String> = ["api.github.com", "github.com", "release-assets.githubusercontent.com",
                                      "objects.githubusercontent.com", "github-releases.githubusercontent.com"]

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", let host = url.host, hosts.contains(host),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private struct UpdateView: View {
    @ObservedObject var updates: UpdateController

    var body: some View {
        if let release = updates.release {
            VStack(alignment: .leading, spacing: 14) {
                Text("AI Usage Tracker \(release.version.description) is available").font(.title2.bold())
                Text("Installed version \(updates.versionLabel)").foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    Text(notes(release)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(idealHeight: 180, maxHeight: 280)
                if let status = updates.status { Text(status).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Link("View release on GitHub", destination: release.page)
                    Spacer()
                    Button("Later") { updates.closeRelease() }.keyboardShortcut(.cancelAction)
                    Button(updates.usesInstaller ? "Open Installer" : "Install and Restart") { updates.install(release) }
                        .keyboardShortcut(.defaultAction).disabled(updates.installing)
                }
            }
            .padding(22)
            .frame(width: 520, height: 355)
        }
    }

    private func notes(_ release: GitHubRelease) -> AttributedString {
        let markdown = release.notes.isEmpty ? "This release has no changelog." : release.notes
        return (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }
}
