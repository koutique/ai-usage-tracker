import AppKit
import Foundation
import ServiceManagement
import UsageCore

@MainActor
final class TrackerStore: ObservableObject {
    struct Preferences: Codable {
        var accounts: [Account] = []
        var executables: [Provider: String] = [:]
        var checkForUpdates: Bool?
        var installUpdatesAutomatically: Bool?
    }

    @Published private(set) var preferences: Preferences
    @Published private(set) var refreshing = Set<UUID>()
    @Published private(set) var signingIn = Set<UUID>()
    @Published private(set) var errors: [UUID: String] = [:]
    @Published var appError: String?
    @Published private(set) var loginStatus: SMAppService.Status = .notRegistered
    @Published private(set) var loginError: String?
    private let loginService = SMAppService.mainApp
    private let root: URL
    private let stateFile: URL
    private let files = FileManager.default

    var accounts: [Account] { preferences.accounts }
    var hasWork: Bool { !refreshing.isEmpty }
    var automaticUpdateChecks: Bool { preferences.checkForUpdates ?? true }
    var automaticUpdateInstallation: Bool { preferences.installUpdatesAutomatically ?? false }
    var launchAtLogin: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }
    var loginNeedsApproval: Bool { loginStatus == .requiresApproval }

    init() {
        let local = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if let location = ProcessInfo.processInfo.environment["AI_USAGE_TRACKER_DATA_DIR"], location.hasPrefix("/") {
            root = URL(fileURLWithPath: location, isDirectory: true)
        } else {
            root = local.appendingPathComponent("AI Usage Tracker", isDirectory: true)
        }
        stateFile = root.appendingPathComponent("settings.json")
        do {
            try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if files.fileExists(atPath: stateFile.path) {
                preferences = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: stateFile))
            } else {
                preferences = Preferences()
            }
        } catch {
            preferences = Preferences()
            appError = "Settings couldn’t be loaded. \(error.localizedDescription)"
        }
    }

    func setAutomaticUpdateChecks(_ enabled: Bool) { update { $0.checkForUpdates = enabled } }

    func setAutomaticUpdateInstallation(_ enabled: Bool) { update { $0.installUpdatesAutomatically = enabled } }

    func refreshLoginStatus() {
        let current = loginService.status
        guard loginStatus != current else { return }
        loginStatus = current
        loginError = nil
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        refreshLoginStatus()
        guard launchAtLogin != enabled else { return }
        loginError = nil
        do {
            if enabled { try loginService.register() }
            else { try loginService.unregister() }
            refreshLoginStatus()
        } catch {
            refreshLoginStatus()
            if launchAtLogin != enabled {
                loginError = "Couldn’t change launch at login. \(error.localizedDescription)"
            }
        }
    }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    func add(provider: Provider, name: String, existingProfile: String?) -> UUID? {
        let path = existingProfile.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        if let path, accounts.contains(where: { $0.provider == provider && $0.existingProfile == path }) {
            appError = "This CLI profile is already connected."
            return nil
        }
        let number = (1...).first { number in
            !accounts.contains { $0.menuLabel.caseInsensitiveCompare("\(provider.shortName)\(number)") == .orderedSame }
        } ?? 1
        let account = Account(provider: provider, name: name, menuLabel: "\(provider.shortName)\(number)", existingProfile: path)
        update { $0.accounts.append(account) }
        return account.id
    }

    func edit(_ id: UUID, name: String, label: String) {
        changeAccount(id) { account in
            account.name = name
            account.menuLabel = String(label.uppercased().prefix(10))
        }
    }

    func remove(_ id: UUID) {
        update { $0.accounts.removeAll { $0.id == id } }
        refreshing.remove(id)
        signingIn.remove(id)
        errors.removeValue(forKey: id)
    }

    func togglePin(_ metric: Metric, on id: UUID) {
        changeAccount(id) { account in
            var pins = account.selectedIDs
            if pins.contains(metric.id) { pins.removeAll { $0 == metric.id } } else { pins.append(metric.id) }
            account.pins = pins
        }
    }

    func importUsage(_ text: String, on id: UUID) -> Bool {
        let metrics = UsagePanel.parse(text)
        guard !metrics.isEmpty else {
            appError = "No usage values found. Paste the limit names and their values from the account’s usage page."
            return false
        }
        changeAccount(id) { $0.importedUsage = Usage(metrics: metrics) }
        return true
    }

    func clearImportedUsage(_ id: UUID) { changeAccount(id) { $0.importedUsage = nil } }

    func restoreDefaults(_ id: UUID) { changeAccount(id) { $0.pins = nil } }

    func setExecutable(_ path: String, for provider: Provider) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        update { $0.executables[provider] = trimmed.isEmpty ? nil : trimmed }
    }

    func refreshAll() {
        for account in accounts { refresh(account.id) }
    }

    func refresh(_ id: UUID) {
        guard let account = accounts.first(where: { $0.id == id }), !refreshing.contains(id), !signingIn.contains(id) else { return }
        do {
            let path = try CLI.locate(account.provider, override: preferences.executables[account.provider])
            let profile = try profile(for: account)
            let probe = try probeDirectory()
            refreshing.insert(id)
            Task {
                let result = await Task.detached(priority: .utility) {
                    Result { try CLI.usage(provider: account.provider, executable: path, profile: profile, directory: probe) }
                }.value
                refreshing.remove(id)
                guard accounts.contains(where: { $0.id == id }) else { return }
                switch result {
                case .success(let usage):
                    errors.removeValue(forKey: id)
                    changeAccount(id) { account in
                        if let previous = account.usage,
                           (previous.account != nil && usage.account != nil && previous.account != usage.account)
                            || (previous.workspace != nil && usage.workspace != nil && previous.workspace != usage.workspace) {
                            account.importedUsage = nil
                        }
                        account.usage = usage
                    }
                case .failure(let error):
                    errors[id] = error.localizedDescription
                    if let trackerError = error as? TrackerError, case .signInRequired = trackerError {
                        changeAccount(id) { $0.usage = nil }
                    }
                }
            }
        } catch { errors[id] = error.localizedDescription }
    }

    func signIn(_ id: UUID) {
        guard let account = accounts.first(where: { $0.id == id }), !signingIn.contains(id), !refreshing.contains(id) else { return }
        do {
            let executable = try CLI.locate(account.provider, override: preferences.executables[account.provider])
            let profile = try profile(for: account)
            let probe = try probeDirectory()
            let handoffs = root.appendingPathComponent("Sign In", isDirectory: true)
            try files.createDirectory(at: handoffs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let handoff = handoffs.appendingPathComponent(UUID().uuidString)
            let script = handoff.appendingPathExtension("command")
            let receipt = handoff.appendingPathExtension("result")
            let arguments = account.provider == .claude ? "auth login --claudeai" : "login"
            let text = """
            #!/bin/sh
            export TRACKER_LOGIN_RESULT=\(quote(receipt.path))
            trap 'exit 1' HUP INT TERM
            trap 'result=$?; echo "$result" > "$TRACKER_LOGIN_RESULT"; /bin/rm -f -- "$0"' EXIT
            unset \(CLI.credentialVariables.joined(separator: " "))
            export \(account.provider.homeVariable)=\(quote(profile.path))
            cd \(quote(probe.path)) || exit 1
            echo 'Complete the provider sign-in in your browser, then return to AI Usage Tracker.'
            \(quote(executable)) \(arguments)
            """
            try Data(text.utf8).write(to: script, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            signingIn.insert(id)
            errors.removeValue(forKey: id)
            changeAccount(id) { account in
                account.usage = nil
                account.importedUsage = nil
            }
            guard NSWorkspace.shared.open(script) else {
                signingIn.remove(id)
                try? files.removeItem(at: script)
                throw TrackerError.requestFailed("Terminal could not open the sign-in command.")
            }
            Task {
                for _ in 0..<600 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if let status = try? String(contentsOf: receipt, encoding: .utf8),
                       let code = Int(status.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        try? files.removeItem(at: receipt)
                        signingIn.remove(id)
                        if code == 0 { refresh(id) }
                        else if accounts.contains(where: { $0.id == id }) { errors[id] = "Sign-in ended before it completed. Try again." }
                        return
                    }
                    if !signingIn.contains(id) { return }
                }
                signingIn.remove(id)
                refresh(id)
            }
        } catch { errors[id] = error.localizedDescription }
    }

    private func profile(for account: Account) throws -> URL {
        if let path = account.existingProfile {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            var directory: ObjCBool = false
            guard files.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else {
                throw TrackerError.requestFailed("The linked CLI profile folder is unavailable.")
            }
            return url
        }
        let profile = root.appendingPathComponent("Profiles/\(account.id.uuidString)", isDirectory: true)
        try files.createDirectory(at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return profile
    }

    private func probeDirectory() throws -> URL {
        let folder = root.resolvingSymlinksInPath().appendingPathComponent("Usage Probe", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard folder.resolvingSymlinksInPath().path == folder.path,
              try files.contentsOfDirectory(atPath: folder.path).isEmpty else {
            throw TrackerError.requestFailed("The tracker’s Usage Probe folder must be an empty local folder.")
        }
        return folder
    }

    private func quote(_ string: String) -> String { "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private func changeAccount(_ id: UUID, _ action: (inout Account) -> Void) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        update { action(&$0.accounts[index]) }
    }

    private func update(_ action: (inout Preferences) -> Void) {
        var changed = preferences
        action(&changed)
        do {
            let data = try JSONEncoder().encode(changed)
            try data.write(to: stateFile, options: .atomic)
            preferences = changed
        } catch { appError = "Settings couldn’t be saved. \(error.localizedDescription)" }
    }
}
