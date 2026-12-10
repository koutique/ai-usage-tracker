import AppKit
import SwiftUI
import UsageCore

private typealias ViewState<Value> = SwiftUI.State<Value>

private struct AccountListHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct TrackerView: View {
    enum Page: Equatable { case overview, add, edit(UUID), importUsage(UUID), settings }

    @ObservedObject var store: TrackerStore
    @ObservedObject var updates: UpdateController
    @ViewState private var page: Page = .overview
    @ViewState private var provider: Provider = .claude
    @ViewState private var accountName = ""
    @ViewState private var menuLabel = ""
    @ViewState private var profilePath: String?
    @ViewState private var cliPaths: [Provider: String] = [:]
    @ViewState private var pendingRemoval: Account?
    @ViewState private var dashboardText = ""
    @ViewState private var accountListHeight: CGFloat = 140

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error = store.appError {
                HStack {
                    Text(error).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button { store.appError = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).accessibilityLabel("Dismiss error")
                }
                .padding(12)
                Divider()
            }
            switch page {
            case .overview: overview
            case .add: accountForm()
            case .edit(let id): accountForm(editing: id)
            case .settings: settings
            case .importUsage(let id): importForm(id)
            }
        }
        .frame(width: 420)
        .confirmationDialog("Disconnect \(pendingRemoval?.name ?? "account")?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { account in
            Button("Disconnect", role: .destructive) { store.remove(account.id); page = .overview }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if page != .overview {
                Button { page = .overview } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless).accessibilityLabel("Back to accounts")
            }
            Text(title).font(.headline)
            Spacer()
            if page == .overview {
                if store.hasWork { ProgressView().controlSize(.small).accessibilityLabel("Refreshing usage") }
                Button { store.refreshAll() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(store.accounts.isEmpty || store.hasWork)
                    .help("Refresh all accounts").accessibilityLabel("Refresh all accounts")
                Button { startAdding() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).help("Add account").accessibilityLabel("Add account")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var title: String {
        switch page {
        case .overview: return "AI Usage"
        case .add: return "Add account"
        case .edit: return "Edit account"
        case .settings: return "Settings"
        case .importUsage: return "Import usage"
        }
    }

    private var overview: some View {
        VStack(spacing: 0) {
            if store.accounts.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "gauge.with.dots.needle.67percent").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("Connect a Claude or ChatGPT account").font(.headline)
                    Button("Add account") { startAdding() }.controlSize(.large)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 27)
            } else {
                accountList
            }
            Divider()
            HStack {
                Button("Settings") {
                    cliPaths = store.preferences.executables
                    store.refreshLoginStatus()
                    page = .settings
                }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16).padding(.vertical, 9)
        }
    }

    private var accountList: some View {
        ScrollView {
            // Measure actual card heights so the scrollbar stays stable as cards enter view.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(store.accounts) { account in accountCard(account) }
            }
            .padding(12)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: AccountListHeight.self, value: geometry.size.height)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: accountListHeight)
        .onPreferenceChange(AccountListHeight.self) { height in
            let fitted = min(475, max(140, ceil(height)))
            if accountListHeight != fitted { accountListHeight = fitted }
        }
    }

    private func accountCard(_ account: Account) -> some View {
        let metrics = account.metrics
        let pins = Set(account.selectedIDs)
        let error = store.errors[account.id]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.name).font(.headline).lineLimit(1)
                    Text([account.provider.rawValue, account.usage?.workspace, account.usage?.plan].compactMap { $0 }
                        .joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let email = account.usage?.account, email != account.name {
                        Text(email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Menu {
                    Button("Refresh") { store.refresh(account.id) }
                        .disabled(store.refreshing.contains(account.id) || store.signingIn.contains(account.id))
                    Button(account.usage == nil ? "Sign in" : "Sign in again") { store.signIn(account.id) }
                        .disabled(store.refreshing.contains(account.id) || store.signingIn.contains(account.id))
                    Button("Edit name and menu label") { startEditing(account) }
                    Button("Open usage dashboard") { NSWorkspace.shared.open(account.provider.usageURL) }
                    Button("Import usage text…") { dashboardText = ""; page = .importUsage(account.id) }
                    if account.importedUsage != nil {
                        Button("Clear imported usage") { store.clearImportedUsage(account.id) }
                    }
                    Button("Restore default pins") { store.restoreDefaults(account.id) }.disabled(account.pins == nil)
                    Divider()
                    Button("Disconnect", role: .destructive) { pendingRemoval = account }
                } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Account actions") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if store.signingIn.contains(account.id) {
                Text("Finish signing in in your browser and Terminal.").font(.caption).foregroundStyle(.secondary)
            } else {
                if let error {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                ForEach(metrics) { metric in
                    Divider()
                    metricRow(metric, account: account, pinned: pins.contains(metric.id), stale: error != nil)
                }
                if let usage = account.usage {
                    if metrics.isEmpty {
                        Text("This account reported no usage meters.").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("\(error == nil ? "Updated" : "Last successful refresh") \(usage.fetchedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                        .font(.caption2).foregroundStyle(.secondary)
                } else if store.refreshing.contains(account.id) {
                    Text("Reading usage…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Sign in") { store.signIn(account.id) }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.52), in: RoundedRectangle(cornerRadius: 9))
    }

    private func metricRow(_ metric: Metric, account: Account, pinned: Bool, stale: Bool) -> some View {
        let reset = metric.resetDescription ?? metric.resetsAt.map { $0.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(metric.name).font(.subheadline)
                if let amount = metric.amount, metric.usedPercent != nil {
                    Text(amount).font(.caption).foregroundStyle(.secondary)
                }
                if let reset {
                    Text("Resets \(reset)").font(.caption).foregroundStyle(.secondary)
                }
                if account.isImported(metric), let captured = account.importedUsage?.fetchedAt {
                    Text("Imported \(captured.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let used = metric.usedPercent {
                    ProgressView(value: Double(used), total: 100)
                        .progressViewStyle(.linear).controlSize(.small)
                        .tint(used >= 90 ? .orange : .accentColor)
                        .accessibilityLabel("\(used) percent used")
                }
            }
            Spacer(minLength: 6)
            Text(metric.usageLabel).font(.system(.subheadline, design: .monospaced).weight(.medium))
                .monospacedDigit().foregroundStyle(stale ? .secondary : .primary)
            Button { store.togglePin(metric, on: account.id) } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .foregroundStyle(pinned ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .help(pinned ? "Remove from menu bar" : "Pin to menu bar")
            .accessibilityLabel("\(pinned ? "Unpin" : "Pin") \(metric.name) for \(account.name)")
        }
    }

    private func accountForm(editing id: UUID? = nil) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if id == nil {
                Picker("Provider", selection: $provider) {
                    ForEach(Provider.allCases) { provider in Text(provider.rawValue).tag(provider) }
                }
                .pickerStyle(.segmented).onChange(of: provider) { _, _ in profilePath = nil }
            }
            TextField("Account name", text: $accountName)
            if id != nil {
                TextField("Menu bar label", text: $menuLabel)
            } else {
                HStack {
                    Button(profilePath == nil ? "Use existing CLI profile…" : "Change CLI profile…") { chooseProfile() }
                    if profilePath != nil { Button("Clear") { profilePath = nil }.buttonStyle(.borderless) }
                }
                if let path = profilePath {
                    Text(path).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("A new profile opens the provider’s sign-in from Terminal.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { page = .overview }.keyboardShortcut(.cancelAction)
                Button(id != nil ? "Save" : profilePath == nil ? "Sign in" : "Connect") {
                    let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let id {
                        store.edit(id, name: name, label: menuLabel.trimmingCharacters(in: .whitespacesAndNewlines))
                    } else if let id = store.add(provider: provider, name: name, existingProfile: profilePath) {
                        if profilePath == nil { store.signIn(id) } else { store.refresh(id) }
                    } else { return }
                    page = .overview
                }
                .keyboardShortcut(.defaultAction)
                .disabled(accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || (id != nil && menuLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(16)
    }

    private func importForm(_ id: UUID) -> some View {
        let account = store.accounts.first { $0.id == id }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Paste the limit names and values from \(account?.name ?? "this account")’s usage dashboard.")
                .font(.subheadline)
            TextEditor(text: $dashboardText)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 130)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
                .accessibilityLabel("Usage dashboard text")
            Text("Imported values are dated snapshots.").font(.caption).foregroundStyle(.secondary)
            HStack {
                if let account {
                    Button("Open dashboard") { NSWorkspace.shared.open(account.provider.usageURL) }
                        .buttonStyle(.borderless)
                }
                Spacer()
                Button("Cancel") { dashboardText = ""; page = .overview }.keyboardShortcut(.cancelAction)
                Button("Import") {
                    if store.importUsage(dashboardText, on: id) { dashboardText = ""; page = .overview }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(dashboardText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Launch at login", isOn: Binding(get: { store.launchAtLogin }, set: store.setLaunchAtLogin))
                .toggleStyle(.switch)
            if store.loginNeedsApproval {
                HStack {
                    Text("Approval required in System Settings.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Login Items") { store.openLoginItemsSettings() }
                }
            }
            if let error = store.loginError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            Divider()
            updateSettings
            Divider()
            ForEach(Provider.allCases) { provider in
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(provider.rawValue) CLI path").font(.subheadline)
                    TextField("Automatic", text: Binding(get: { cliPaths[provider] ?? "" }, set: { cliPaths[provider] = $0 }))
                    if let executable = try? CLI.locate(provider, override: nil), (cliPaths[provider] ?? "").isEmpty {
                        Text(executable).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { page = .overview }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    for provider in Provider.allCases { store.setExecutable(cliPaths[provider] ?? "", for: provider) }
                    page = .overview
                    store.refreshAll()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }

    private var updateSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Version \(updates.versionLabel)").font(.subheadline)
                Spacer()
                Button("Check for Updates…") { updates.check(manual: true) }
                    .disabled(updates.checking || updates.installing)
            }
            Toggle("Check for updates automatically", isOn: Binding(
                get: { store.automaticUpdateChecks }, set: updates.setAutomaticChecks
            )).toggleStyle(.switch)
            Toggle("Install updates automatically", isOn: Binding(
                get: { store.automaticUpdateInstallation }, set: updates.setAutomaticInstallation
            )).toggleStyle(.switch).disabled(!store.automaticUpdateChecks)
            if let status = updates.status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            if let release = updates.release, !updates.installing {
                Button("View update \(release.version.description)…") { updates.showRelease() }
                    .buttonStyle(.borderless)
            }
        }
    }

    private func startAdding() {
        provider = .claude
        accountName = ""
        profilePath = nil
        page = .add
    }

    private func startEditing(_ account: Account) {
        accountName = account.name
        menuLabel = account.menuLabel
        page = .edit(account.id)
    }

    private func chooseProfile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(provider.defaultHome)
        panel.prompt = "Use Profile"
        if panel.runModal() == .OK { profilePath = panel.url?.path }
    }
}
