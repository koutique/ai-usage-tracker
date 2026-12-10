import CoreFoundation
import Foundation

public enum CodexUsage {
    public static func parse(_ result: [String: Any], account: [String: Any]) -> Usage {
        let main = result["rateLimits"] as? [String: Any] ?? [:]
        var buckets = result["rateLimitsByLimitId"] as? [String: [String: Any]] ?? [:]
        let mainID = main["limitId"] as? String ?? "codex"
        if !main.isEmpty {
            buckets[mainID] = main.merging(buckets[mainID] ?? [:]) { old, new in
                new is NSNull ? old : new
            }
        }
        let ordered = buckets.keys.sorted { first, second in
            if first == mainID { return second != mainID }
            if second == mainID { return false }
            return first < second
        }
        var metrics: [Metric] = []
        var seenBalances = Set<String>()
        for id in ordered {
            guard let bucket = buckets[id] else { continue }
            let general = id == mainID || id == "codex"
            let name = bucket["limitName"] as? String ?? bucket["normalModelSlug"] as? String
                ?? id.replacingOccurrences(of: "_", with: " ")
            let short = name.split(separator: " ").last.map { String($0.prefix(6)).uppercased() } ?? "LIMIT"
            for key in bucket.keys.sorted() {
                guard let window = bucket[key] as? [String: Any],
                      let used = number(window["usedPercent"]),
                      let percent = Metric.percentRemaining(used, reportsUsed: true) else { continue }
                let minutes = number(window["windowDurationMins"]).flatMap { (1...525_600_000).contains($0) ? Int($0) : nil }
                let duration = durationLabel(minutes)
                let baseID = "\(id).\(minutes.map(String.init) ?? key)"
                let metricID = metrics.contains { $0.id == baseID } ? "\(baseID).\(key)" : baseID
                metrics.append(Metric(id: metricID, name: general ? duration.name : "\(name) · \(duration.name)",
                                      abbreviation: general ? duration.short : "\(short) \(duration.short)",
                                      remaining: percent, resetsAt: date(window["resetsAt"]),
                                      generalWindow: general ? duration.kind : nil))
            }
            if let limit = bucket["individualLimit"] as? [String: Any], let cap = limit["limit"] as? String,
               let used = limit["used"] as? String {
                let unit = limit["unit"] as? String == "usd" ? "USD" : "credits"
                let unlimited = cap.lowercased() == "unlimited"
                let pct = unlimited ? nil : number(limit["remainingPercent"]).flatMap {
                    Metric.percentRemaining($0, reportsUsed: false)
                }
                let caption = unlimited ? "\(used) \(unit) used · unlimited" : "\(used) / \(cap) \(unit) used"
                metrics.append(Metric(id: "\(id).spend", name: general ? "Monthly spending limit" : "\(name) · Spending limit",
                                      abbreviation: general ? "BUDGET" : "\(short) CAP", remaining: pct,
                                      amount: caption, resetsAt: date(limit["resetsAt"])))
            }
            if let credit = bucket["credits"] as? [String: Any] {
                let balance = (credit["unlimited"] as? Bool == true) ? "Unlimited"
                    : (credit["balance"] as? String).map { "\($0) credits" }
                if let balance, general || seenBalances.isEmpty || !seenBalances.contains(balance) {
                    seenBalances.insert(balance)
                    metrics.append(Metric(id: "\(id).credits", name: general ? "Credit balance" : "\(name) · Credits",
                                          abbreviation: "CREDITS", amount: balance))
                }
            }
        }
        if let resets = result["rateLimitResetCredits"] as? [String: Any], let count = resets["availableCount"] as? Int {
            metrics.append(Metric(id: "reset-credits", name: "Limit resets available", abbreviation: "RESETS",
                                  amount: String(count)))
        }
        return Usage(metrics: metrics, account: account["email"] as? String, workspace: account["workspaceName"] as? String,
                     plan: account["planType"] as? String ?? main["planType"] as? String)
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.doubleValue }
        return (value as? String).flatMap(Double.init)
    }

    private static func date(_ value: Any?) -> Date? {
        guard let seconds = number(value), seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private static func durationLabel(_ minutes: Int?) -> (name: String, short: String, kind: LimitWindow?) {
        guard let minutes else { return ("Usage limit", "LIMIT", nil) }
        switch minutes {
        case 300: return ("5-hour", "5H", .fiveHours)
        case 10_080: return ("Weekly", "7D", .weekly)
        case 40_320...44_640 where minutes.isMultiple(of: 1440):
            return ("Monthly (\(minutes / 1440) days)", "\(minutes / 1440)D", .monthly)
        case let value where value.isMultiple(of: 1440): return ("\(value / 1440)-day", "\(value / 1440)D", nil)
        case let value where value.isMultiple(of: 60): return ("\(value / 60)-hour", "\(value / 60)H", nil)
        default: return ("\(minutes)-minute", "\(minutes)M", nil)
        }
    }
}

public enum UsagePanel {
    public static func parse(_ screen: String) -> [Metric] {
        var metrics: [Metric] = []
        var section: (name: String, abbreviation: String, id: String, general: LimitWindow?)?
        var index: Int?
        for raw in screen.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│┃║")))
            let lower = line.lowercased()
            if lower.contains("contributing to your") || lower.hasPrefix("usage breakdown") || lower.hasPrefix("usage insights") || lower.hasPrefix("usage breakdown by") {
                break
            }
            if let heading = heading(line) {
                section = heading
                index = nil
            }
            guard let section else { continue }
            if let reset = captures("(?i)\\breset(?:s|ting)?\\s*:?\\s+(.+)", in: line), let index {
                metrics[index].resetDescription = reset[1]
                metrics[index].resetsAt = resetDate(reset[1])
                continue
            }
            let percentage = captures("(?i)([0-9]+(?:\\.[0-9]+)?)\\s*%\\s*(used|utili[sz]ed|left|remaining|available)?", in: line)
            let fraction = captures(#"(?i)([$€£]?[\d,.]+)\s*(?:/|of)\s*([$€£]?[\d,.]+)(?:\s+(?:credits?|tasks?|reviews?|USD))?(?:\s+(used|left|remaining|available))?"#, in: line)
            let balance = captures(#"(?i)([$€£][\d,.]+)\s+(?:credit\s+)?(?:balance|remaining|left|available|spent|used)"#, in: line)
                ?? captures(#"(?i)([\d,.]+\s+(?:credits?|tasks?|reviews?)\s+(?:remaining|left|available))"#, in: line)
            guard percentage != nil || fraction != nil || balance != nil else { continue }
            let percent: Int?
            if let percentage, let value = Double(percentage[1]) {
                let remaining = ["left", "remaining", "available"].contains(percentage[2].lowercased())
                percent = Metric.percentRemaining(value, reportsUsed: !remaining)
            } else if let fraction, let value = quantity(fraction[1]), let cap = quantity(fraction[2]), cap > 0 {
                percent = Metric.percentRemaining(value / cap * 100, reportsUsed: !["left", "remaining", "available"].contains(fraction[3].lowercased()))
            } else {
                percent = nil
            }
            let new = Metric(id: section.id, name: section.name, abbreviation: section.abbreviation, remaining: percent,
                             amount: fraction?[0] ?? balance?[0], generalWindow: section.general)
            if let existing = metrics.firstIndex(where: { $0.id == new.id }) {
                let old = metrics[existing]
                metrics[existing] = Metric(id: new.id, name: new.name, abbreviation: new.abbreviation,
                                           remaining: new.remaining ?? old.remaining, amount: new.amount ?? old.amount,
                                           resetsAt: old.resetsAt, resetDescription: old.resetDescription, generalWindow: new.generalWindow)
                index = existing
            } else {
                metrics.append(new)
                index = metrics.count - 1
            }
        }
        return metrics
    }

    private static func heading(_ line: String) -> (String, String, String, LimitWindow?)? {
        let pattern = #"(?i)^\s*((?:current (?:session|week|month|day)|(?:5[ -]hour|weekly|monthly|daily) (?:usage |spending )?limit|all models|extra usage|usage credits|spending limit|cloud credits|daily routines|(?:github )?code review(?: usage limit)?|deep research|(?:[\w][\w .+/-]*?)\s+(?:weekly|monthly|daily) limit)(?:\s*\([^)]*\))?)"#
        guard let match = captures(pattern, in: line) else { return nil }
        let name = match[1]
        switch name.lowercased().replacingOccurrences(of: "5 hour", with: "5-hour") {
        case "current session", "5-hour limit", "5-hour usage limit": return ("5-hour", "5H", "session", .fiveHours)
        case "current week", "current week (all models)", "weekly limit", "weekly usage limit", "all models":
            return ("Weekly · All models", "7D", "weekly", .weekly)
        case "current month", "current month (all models)", "monthly limit", "monthly usage limit":
            return ("Monthly · All models", "MONTH", "monthly", .monthly)
        case "current day", "daily limit", "daily usage limit": return ("Daily", "1D", "daily", nil)
        case "extra usage", "usage credits", "spending limit", "monthly spending limit":
            return ("Extra usage budget", "BUDGET", "extra-usage", nil)
        case "cloud credits": return ("Cloud credits", "CLOUD", "cloud-credits", nil)
        case "daily routines": return ("Daily Routines", "ROUTINES", "routines", nil)
        case "code review", "github code review", "code review usage limit", "github code review usage limit":
            return ("GitHub code review", "REVIEW", "github-code-review", nil)
        case "deep research": return ("Deep Research", "RESEARCH", "deep-research", nil)
        default:
            let scope = captures(#"\(([^)]+)\)"#, in: name)?[1] ?? name
            let period = name.lowercased().contains("month") ? "MONTH" : name.lowercased().contains("day") ? "1D" : "7D"
            let short = scope.prefix(8).uppercased()
            let key = identifier(scope).replacingOccurrences(of: "-weekly-limit", with: "")
                .replacingOccurrences(of: "-monthly-limit", with: "").replacingOccurrences(of: "-daily-limit", with: "")
            return (name, "\(short) \(period)", "\(period.lowercased()).\(key)", nil)
        }
    }

    private static func quantity(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: "").filter { $0.isNumber || $0 == "." })
    }

    private static func resetDate(_ text: String) -> Date? {
        let parser = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        return parser?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.date
    }
}
