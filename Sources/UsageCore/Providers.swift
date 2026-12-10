import Foundation

public enum CLI {
    public static func locate(_ provider: Provider, override: String?) throws -> String {
        let files = FileManager.default
        if let override, !override.isEmpty {
            let path = (override as NSString).expandingTildeInPath
            guard files.isExecutableFile(atPath: path) else { throw TrackerError.missingCLI(provider) }
            return path
        }
        let home = files.homeDirectoryForCurrentUser
        let common = [home.appendingPathComponent(".local/bin").path,
                      home.appendingPathComponent(".npm-global/bin").path,
                      "/opt/homebrew/bin", "/usr/local/bin"]
        let inherited = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        var paths = (common + inherited).filter { $0.hasPrefix("/") }.map { $0 + "/" + provider.executable }
        if provider == .chatGPT {
            paths += ["/Applications/ChatGPT.app/Contents/Resources/codex", "/Applications/Codex.app/Contents/Resources/codex"]
            for editor in [".vscode/extensions", ".cursor/extensions"] {
                let root = home.appendingPathComponent(editor)
                let children = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
                #if arch(arm64)
                let arch = "macos-aarch64"
                #else
                let arch = "macos-x86_64"
                #endif
                paths += children.filter { $0.lastPathComponent.hasPrefix("openai.chatgpt-") }
                    .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
                    .map { $0.appendingPathComponent("bin/\(arch)/codex").path }
            }
        }
        guard let path = paths.first(where: { files.isExecutableFile(atPath: $0) }) else { throw TrackerError.missingCLI(provider) }
        return path
    }

    public static let credentialVariables = ["OPENAI_API_KEY", "CODEX_ACCESS_TOKEN", "CODEX_API_KEY", "CHATGPT_AUTH_TOKEN",
                                             "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR",
                                             "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL",
                                             "CLAUDE_CODE_SIMPLE", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX",
                                             "CLAUDE_CODE_USE_FOUNDRY", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT",
                                             "CODEX_SQLITE_HOME", "CODEX_HOME", "CLAUDE_CONFIG_DIR"]

    private static func environment(for provider: Provider, profile: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        for key in credentialVariables { environment.removeValue(forKey: key) }
        environment[provider.homeVariable] = profile.path
        return environment
    }

    public static func usage(provider: Provider, executable: String, profile: URL, directory: URL) throws -> Usage {
        let environment = environment(for: provider, profile: profile)
        switch provider {
        case .chatGPT:
            let rpc = try CodexRPC(executable: executable, environment: environment, directory: directory)
            let response = try rpc.request("account/read", parameters: ["refreshToken": false])
            guard let account = response["account"] as? [String: Any], account["type"] as? String == "chatgpt" else {
                throw TrackerError.signInRequired(provider)
            }
            let result = try rpc.request("account/rateLimits/read", parameters: ["excludeResetCreditDetails": true])
            return CodexUsage.parse(result, account: account)
        case .claude:
            return try claudeUsage(executable: executable, environment: environment, directory: directory)
        }
    }

    private static func claudeUsage(executable: String, environment: [String: String], directory: URL) throws -> Usage {
        let auth = try ChildProcess(executable: executable, arguments: ["auth", "status", "--json"],
                                    environment: environment, directory: directory)
        auth.closeInput()
        let data = try auth.collect(timeout: 10)
        let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let info, info["loggedIn"] as? Bool == true,
              info["authMethod"] as? String != "api_key", info["authMethod"] as? String != "apiKey" else {
            throw TrackerError.signInRequired(.claude)
        }
        var terminal = TerminalScreen()
        var env = environment
        env["TERM"] = "xterm-256color"
        env["LC_ALL"] = "en_US.UTF-8"
        env["DISABLE_AUTOUPDATER"] = "1"
        let setup = "/bin/stty cols \(terminal.width) rows \(terminal.height); exec \"$@\""
        let arguments = ["-q", "/dev/null", "/bin/sh", "-c", setup, "claude-usage", executable,
                         "--safe-mode", "--no-chrome", "--strict-mcp-config", "--tools", "",
                         "--permission-mode", "plan", "--ax-screen-reader"]
        let session = try ChildProcess(executable: "/usr/bin/script", arguments: arguments, environment: env, directory: directory)
        let deadline = ProcessInfo.processInfo.systemUptime + 25
        var startup = ClaudeStartup()
        var lastMetrics: [Metric] = []
        var readySince: TimeInterval?
        while ProcessInfo.processInfo.systemUptime < deadline {
            let read = try session.read()
            if case .bytes(let data) = read { terminal.feed(data) }
            let screen = terminal.text
            let lower = screen.lowercased()
            if !startup.submittedUsage {
                if let input = startup.input(for: screen) { try session.send(input) }
            } else {
                let metrics = UsagePanel.parse(screen)
                let loading = lower.contains("refreshing") || lower.contains("loading usage")
                if !loading, !metrics.isEmpty {
                    if metrics != lastMetrics || readySince == nil { readySince = ProcessInfo.processInfo.systemUptime }
                    lastMetrics = metrics
                    if let readySince, ProcessInfo.processInfo.systemUptime - readySince >= 1.5 { break }
                } else {
                    readySince = nil
                }
            }
            if case .ended = read { break }
        }
        guard startup.submittedUsage else {
            throw TrackerError.requestFailed("Claude Code did not reach its prompt. Finish Claude Code setup for this profile, then refresh.")
        }
        guard !lastMetrics.isEmpty, readySince != nil else {
            throw TrackerError.requestFailed("Claude Code’s /usage panel did not return numeric limits. Check Settings → Usage in Claude and try again.")
        }
        try? session.send("\u{1B}\u{03}\u{03}")
        return Usage(metrics: lastMetrics, account: info["email"] as? String,
                     workspace: info["orgName"] as? String, plan: info["subscriptionType"] as? String)
    }
}

struct ClaudeStartup {
    private var selectedTheme = false
    private var passedIntroduction = false
    private var acceptedTrust = false
    private var skippedTerminalSetup = false
    private(set) var submittedUsage = false

    mutating func input(for screen: String) -> String? {
        guard !submittedUsage else { return nil }
        let lower = screen.lowercased()
        let lines = screen.split(separator: "\n").map(String.init)
        let numbered = lower.contains("select with numbers")
        if !selectedTheme, lower.contains("choose the text style") {
            let choice = lines.first { $0.localizedCaseInsensitiveContains("current:") }
                ?? lines.first { $0.localizedCaseInsensitiveContains("auto (match terminal)") }
            if numbered, let choice, let digit = number(of: choice) {
                selectedTheme = true
                return "\(digit)\r"
            }
            if lines.contains(where: { $0.hasPrefix("❯") && $0.localizedCaseInsensitiveContains("mode") }) {
                selectedTheme = true
                return "\r"
            }
            return nil
        }
        if !passedIntroduction, lower.contains("security notes:"), lower.contains("press enter to continue") {
            passedIntroduction = true
            return "\r"
        }
        if !acceptedTrust, lower.contains("trust this folder") || lower.contains("trust the files") {
            // Usage probes run in the tracker’s dedicated empty directory.
            guard let yes = lines.first(where: { $0.localizedCaseInsensitiveContains("Yes, I trust") }) else { return nil }
            if yes.lowercased().hasPrefix("y.") {
                guard lower.contains("enter y/n:") else { return nil }
                acceptedTrust = true
                return "y\r"
            }
            acceptedTrust = true
            if numbered, let digit = number(of: yes) { return "\(digit)\r" }
            return yes.contains("❯") || yes.hasPrefix(">") ? "\r" : "\u{1B}[A\r"
        }
        if !skippedTerminalSetup, lower.contains("terminal setup") {
            guard let skip = lines.first(where: {
                $0.localizedCaseInsensitiveContains("skip") || $0.localizedCaseInsensitiveContains("no, ")
            }), let digit = number(of: skip) else { return nil }
            skippedTerminalSetup = true
            return "\(digit)\r"
        }
        if lower.contains("for shortcuts") || lines.contains(where: { $0.hasPrefix("❯") || $0 == ">" || $0 == "$" }) {
            submittedUsage = true
            return "/usage\r"
        }
        return nil
    }

    private func number(of line: String) -> String? {
        captures(#"^\s*([1-9])\."#, in: line)?[1]
    }
}
