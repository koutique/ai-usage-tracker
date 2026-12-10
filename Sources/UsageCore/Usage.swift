import Foundation

public enum Provider: String, Codable, CaseIterable, Identifiable {
    case claude = "Claude"
    case chatGPT = "ChatGPT"

    public var id: String { rawValue }
    public var shortName: String { self == .claude ? "CL" : "GPT" }
    public var executable: String { self == .claude ? "claude" : "codex" }
    public var homeVariable: String { self == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME" }
    public var defaultHome: String { self == .claude ? ".claude" : ".codex" }
    public var usageURL: URL {
        switch self {
        case .claude: return URL(string: "https://claude.ai/settings/usage")!
        case .chatGPT: return URL(string: "https://chatgpt.com/codex/settings/usage")!
        }
    }
}

public enum LimitWindow: String, Codable {
    case fiveHours, weekly, monthly
}

public struct Metric: Identifiable, Codable, Equatable {
    public let id: String
    public let name: String
    public let abbreviation: String
    public var remaining: Int?
    public let amount: String?
    public var resetsAt: Date?
    public var resetDescription: String?
    public let generalWindow: LimitWindow?

    public init(id: String, name: String, abbreviation: String, remaining: Int? = nil,
                amount: String? = nil, resetsAt: Date? = nil, resetDescription: String? = nil,
                generalWindow: LimitWindow? = nil) {
        self.id = id
        self.name = name
        self.abbreviation = abbreviation
        self.remaining = remaining.map { min(100, max(0, $0)) }
        self.amount = amount
        self.resetsAt = resetsAt
        self.resetDescription = resetDescription
        self.generalWindow = generalWindow
    }

    public var usedPercent: Int? { remaining.map { 100 - $0 } }
    public var value: String { usedPercent.map { "\($0)%" } ?? amount ?? "—" }
    public var usageLabel: String { usedPercent.map { "\($0)% used" } ?? value }

    public static func percentRemaining(_ value: Double, reportsUsed: Bool) -> Int? {
        guard value.isFinite, value >= 0 else { return nil }
        let clamped = min(100, value)
        return Int((reportsUsed ? 100 - clamped : clamped).rounded())
    }
}

public struct Usage: Codable, Equatable {
    public var metrics: [Metric]
    public var account: String?
    public var workspace: String?
    public var plan: String?
    public var fetchedAt: Date

    public init(metrics: [Metric], account: String? = nil, workspace: String? = nil,
                plan: String? = nil, fetchedAt: Date = Date()) {
        self.metrics = metrics
        self.account = account
        self.workspace = workspace
        self.plan = plan
        self.fetchedAt = fetchedAt
    }
}

public struct Account: Identifiable, Codable, Equatable {
    public var id: UUID
    public let provider: Provider
    public var name: String
    public var menuLabel: String
    public let existingProfile: String?
    public var pins: [String]?
    public var usage: Usage?
    public var importedUsage: Usage?

    public init(id: UUID = UUID(), provider: Provider, name: String, menuLabel: String,
                existingProfile: String? = nil) {
        self.id = id
        self.provider = provider
        self.name = name
        self.menuLabel = menuLabel
        self.existingProfile = existingProfile
    }

    public var metrics: [Metric] {
        let live = usage?.metrics ?? []
        let imported = (importedUsage?.metrics ?? []).filter { candidate in
            !live.contains { metric in
                metric.id == candidate.id || metric.name == candidate.name
                    || (metric.generalWindow != nil && metric.generalWindow == candidate.generalWindow)
            }
        }
        return live + imported
    }

    public func isImported(_ metric: Metric) -> Bool {
        usage?.metrics.contains(where: { $0.id == metric.id }) != true
            && importedUsage?.metrics.contains(where: { $0.id == metric.id }) == true
    }

    public var selectedIDs: [String] {
        if let pins { return pins }
        let windows: [LimitWindow] = provider == .claude ? [.fiveHours, .weekly] : [.weekly]
        return windows.compactMap { window in metrics.first { $0.generalWindow == window }?.id }
    }

    public var pinnedMetrics: [Metric] {
        selectedIDs.compactMap { id in metrics.first { $0.id == id } }
    }
}

public enum TrackerError: LocalizedError {
    case missingCLI(Provider)
    case signInRequired(Provider)
    case requestFailed(String)
    case timedOut(String)

    public var errorDescription: String? {
        switch self {
        case .missingCLI(let provider):
            return "Install the \(provider.executable) CLI or select its executable in Settings."
        case .signInRequired(let provider):
            return "Sign in to a \(provider.rawValue) subscription with this profile."
        case .requestFailed(let message), .timedOut(let message):
            return message
        }
    }
}

func captures(_ pattern: String, in text: String) -> [String]? {
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (0..<match.numberOfRanges).map { index in
        Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
    }
}

func identifier(_ text: String) -> String {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
}
