import Foundation
import Testing
@testable import UsageCore

struct UsageCoreTests {
    @Test func testShowsPercentUsedFromExistingSnapshots() {
        let empty = Metric(id: "weekly", name: "Weekly", abbreviation: "7D", remaining: 100)
        let exhausted = Metric(id: "weekly", name: "Weekly", abbreviation: "7D", remaining: 0)
        #expect(empty.value == "0%")
        #expect(empty.usageLabel == "0% used")
        #expect(exhausted.usageLabel == "100% used")
    }

    @Test func testCodexDiscoversDistinctBucketsAndKeepsTheDefaultGeneral() throws {
        let result = try JSONSerialization.jsonObject(with: Data("""
        {
          "rateLimits": {"limitId":"codex", "secondary":{"usedPercent":26,"windowDurationMins":10080}},
          "rateLimitsByLimitId": {
            "codex": {"limitId":"codex","primary":{"usedPercent":10,"windowDurationMins":43200},
                      "secondary":null,"individualLimit":{"limit":"250","used":"50","remainingPercent":80}},
            "model": {"limitName":"Special Model", "primary":{"usedPercent":83,"windowDurationMins":10080}},
            "reviews": {"primary":{"usedPercent":18,"windowDurationMins":1440},"future":{"usedPercent":7,"windowDurationMins":60}},
            "invalid": {"primary":{"usedPercent":true,"windowDurationMins":300}}
          },
          "rateLimitResetCredits":{"availableCount":2}
        }
        """.utf8)) as! [String: Any]
        let usage = CodexUsage.parse(result, account: [:])
        #expect(usage.metrics.count == 7)
        #expect(usage.metrics.first { $0.generalWindow == .monthly }?.remaining == 90)
        #expect(usage.metrics.first { $0.id == "model.10080" }?.remaining == 17)
        #expect(usage.metrics.first { $0.id == "codex.spend" }?.remaining == 80)
        #expect(usage.metrics.first { $0.id == "reset-credits" }?.value == "2")
        var account = Account(provider: .chatGPT, name: "Work", menuLabel: "GPTW")
        account.usage = usage
        #expect(account.pinnedMetrics.map(\.remaining) == [74])
        account.pins = ["model.10080", "codex.43200"]
        #expect(account.pinnedMetrics.map(\.remaining) == [17, 90])
    }

    @Test func testClaudeDiscoversGeneralAndScopedLimitsAndSkipsUsageShares() {
        let metrics = UsagePanel.parse("""
        Usage
        Current session
        18% used
        Resets 5pm (Europe/Madrid)
        Current week (all models)
        63% left
        Current week (Fable)
        113% used
        Current month (all models)
        15% used
        Extra usage
        $12.30 / $30.00 used
        What's contributing to your limits usage?
        Weekly limit (Other)
        99% used
        """)
        #expect(metrics.map(\.remaining) == [82, 63, 0, 85, 59])
        #expect(metrics.first?.resetDescription == "5pm (Europe/Madrid)")
        var account = Account(provider: .claude, name: "Personal", menuLabel: "CLP")
        account.usage = Usage(metrics: metrics)
        #expect(account.selectedIDs == ["session", "weekly"])
    }

    @Test func testNoGeneralWeeklyDoesNotPinAScopedWindowOrMonthlyWindow() {
        var account = Account(provider: .claude, name: "Other", menuLabel: "CL2")
        account.usage = Usage(metrics: UsagePanel.parse("Current week (Fable)\n55% used\nCurrent month\n41% used"))
        #expect(account.selectedIDs.isEmpty)
        #expect(account.usage?.metrics.count == 2)
    }

    @Test func testDashboardSupplementKeepsLiveWeeklyAndAddsBrowserOnlyMetrics() {
        var account = Account(provider: .chatGPT, name: "Work", menuLabel: "GPTW")
        account.usage = Usage(metrics: [Metric(id: "codex.10080", name: "Weekly", abbreviation: "7D", remaining: 67,
                                             generalWindow: .weekly)])
        account.importedUsage = Usage(metrics: UsagePanel.parse("""
        Weekly usage limit
        80% remaining
        Code review
        12 of 20 reviews remaining
        Deep Research
        4 tasks left
        """))
        #expect(account.metrics.map(\.id) == ["codex.10080", "github-code-review", "deep-research"])
        #expect(account.metrics.map(\.value) == ["33%", "40%", "4 tasks left"])
        #expect(account.pinnedMetrics.map(\.remaining) == [67])
    }

    @Test func testTerminalReadsRepaintedPercentagesAndSplitEscapeCommands() {
        var terminal = TerminalScreen(width: 50, height: 8)
        terminal.feed(Data("Current session\r\n84% used\r\nCurrent week (all models)\r\n58% used\u{1B}[".utf8))
        terminal.feed(Data("2;1H\u{1B}[2K17% used".utf8))
        #expect(UsagePanel.parse(terminal.text).map(\.remaining) == [83, 42])
    }

    @Test func testClaudeHandlesNumberedFirstRunPromptsBeforeReadingUsage() {
        var startup = ClaudeStartup()
        let chooseTheme = """
        Choose the text style that looks best with your terminal
        1. Auto (match terminal)
        2. current: Dark mode
        Select with numbers [1-7]. Then Enter to submit:
        """
        #expect(startup.input(for: "Choose the text style that looks best with your terminal") == nil)
        #expect(startup.input(for: chooseTheme) == "2\r")
        #expect(startup.input(for: chooseTheme) == nil)
        #expect(startup.input(for: "Security notes:\nPress Enter to continue…") == "\r")
        let chooseTrust = """
        Permission Required: Accessing workspace:
        y. Yes, I trust this folder
        n. No, exit
        Enter y/n:
        Enter to confirm · Esc to cancel
        """
        #expect(startup.input(for: "y. Yes, I trust this folder") == nil)
        #expect(startup.input(for: chooseTrust) == "y\r")
        #expect(startup.input(for: "plan mode on (shift+tab to cycle)\n$") == "/usage\r")
        #expect(startup.submittedUsage)
        #expect(startup.input(for: "$") == nil)
    }

    @Test func testProviderTransportsWithSeparateProfiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = try fixture("claude", in: root, contents: #"""
        #!/bin/sh
        case "$1" in
          auth)
            test -n "$CLAUDE_CONFIG_DIR" || exit 1
            echo '{"loggedIn":true,"email":"claude@example.test","subscriptionType":"max"}'
            ;;
          *)
            printf 'Press ? for shortcuts\n> \n'
            IFS= read -r command
            test "$command" = '/usage' || exit 1
            printf 'Current session\n30%% used\nCurrent week (all models)\n40%% used\nCurrent week (Fable)\n50%% used\n'
            /bin/sleep 3
            ;;
        esac
        """#)
        let codex = try fixture("codex", in: root, contents: #"""
        #!/bin/sh
        test -n "$CODEX_HOME" || exit 1
        while IFS= read -r message; do
          case "$message" in
            *'"initialize"'*) echo '{"id":1,"result":{}}' ;;
            *'"account/read"'*) echo '{"id":2,"result":{"account":{"type":"chatgpt","email":"gpt@example.test"}}}' ;;
            *'"account/rateLimits/read"'*) echo '{"id":3,"result":{"rateLimits":{"secondary":{"usedPercent":22,"windowDurationMins":10080}}}}' ;;
          esac
        done
        """#)
        let claudeUsage = try CLI.usage(provider: .claude, executable: claude, profile: root, directory: root)
        let codexUsage = try CLI.usage(provider: .chatGPT, executable: codex, profile: root, directory: root)
        #expect(claudeUsage.metrics.map(\.remaining) == [70, 60, 50])
        #expect(codexUsage.metrics.map(\.remaining) == [78])
        #expect(claudeUsage.account != codexUsage.account)
    }

    private func fixture(_ name: String, in directory: URL, contents: String) throws -> String {
        let file = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file.path
    }
}
