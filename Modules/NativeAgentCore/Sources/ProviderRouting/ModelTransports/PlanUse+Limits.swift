import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PlanUse+Limits.swift` | Named windows, extra usage, spend limits and reset grants from Codex and Claude account replies |

extension PlanUse.Reading {
    typealias Fields = [String: JSONValue]

    private func title(_ value: JSONValue?) -> String {
        guard let name = value?.trimmedString else { return "Limit reset" }
        return NativeAppSecretRedactor.redactText(name.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    private func instant(_ value: JSONValue?) -> Date? {
        guard let seconds = value?.finiteDoubleValue, (1...253_402_300_799).contains(seconds) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    mutating func codex(_ reply: Fields) {
        var buckets = reply["rateLimitsByLimitId"]?.objectValue ?? [:]
        let limits = reply["rateLimits"]?.objectValue ?? buckets["codex"]?.objectValue
        if let limits {
            let key = limits["limitId"]?.trimmedString ?? "codex"
            if buckets[key] == nil { buckets[key] = .object(limits) }
            if let plan = PlanUse.label(limits["planType"]?.stringValue) { put("plan", .plan(plan)) }
            if let credit = limits["credits"]?.objectValue ?? buckets["codex"]?.objectValue?["credits"]?.objectValue {
                if let has = credit["hasCredits"]?.boolValue { put("available", .available(has)) }
                if let unlimited = credit["unlimited"]?.boolValue { put("unlimited", .unlimited(unlimited)) }
                if let balance = PlanUse.amount(credit["balance"]?.stringValue) { put("balance", .balance(balance)) }
            }
        }
        for (key, value) in buckets {
            guard let bucket = value.objectValue, let id = PlanUse.label(bucket["limitId"]?.stringValue ?? key) else { continue }
            let family = id == "codex" ? "" : PlanUse.label(bucket["limitName"]?.stringValue) ?? id
            for slot in ["primary", "secondary"] {
                guard let row = bucket[slot]?.objectValue else { continue }
                window(slot, id: id, family: family, minutes: row["windowDurationMins"]?.finiteDoubleValue,
                       used: row["usedPercent"]?.finiteDoubleValue, reset: row["resetsAt"]?.finiteDoubleValue)
            }
            let prefix = family.isEmpty ? "Spending limit" : family + " spending limit"
            if let cap = bucket["individualLimit"]?.objectValue, let used = money(cap["used"]) {
                let unit = cap["unit"] == .string("usd") ? "USD" : "credits"
                if let limit = money(cap["limit"]) {
                    let reset = instant(cap["resetsAt"])
                    let left = difference(limit, used)
                    let words = prefix + " · \(left) \(unit) left of \(limit)" + (reset == nil ? ", reset unknown" : ", resets")
                    put("private.cap." + id, .detail(words, until: reset))
                } else if cap["limit"] == .string("unlimited") {
                    put("private.cap." + id, .detail(prefix + " · unlimited, \(used) \(unit) spent"))
                }
                put("private.cap." + id + ".reached", .detail(""))
            } else if let reached = bucket["spendControlReached"]?.boolValue {
                put("private.cap." + id + ".reached", .detail(reached ? prefix + " reached" : ""))
            }
        }
        if let allowed = reply["ordinaryUsageAllowed"]?.boolValue {
            put("included", .detail(allowed ? "Included usage allowed" : "Included usage blocked"))
        }
        if let summary = reply["rateLimitResetCredits"]?.objectValue {
            let count = summary["availableCount"]?.nonnegativeInt64.map { Int($0) }
            let credits = JSONValue.objectArray(summary["credits"]).map { row in
                let status = row["status"]?.stringValue ?? ""
                return PlanUse.Reset(title: title(row["title"]), status: ["available", "redeeming", "redeemed"].contains(status) ? status : "status unknown",
                                     expiry: instant(row["expiresAt"]), neverExpires: row["expiresAt"] == .null)
            }
            if let count, count > 0, credits.isEmpty, summary["credits"] != .array([]) {
                put("private.resetCount", .resets(count: count, credits: []))
            } else if count != nil || !credits.isEmpty || summary["credits"] == .array([]) {
                put("resets", .resets(count: count, credits: credits))
            }
        }
    }

    mutating func claude(_ reply: Fields) {
        for (key, value) in reply where key == "five_hour" || key == "seven_day" || key.hasPrefix("seven_day_") {
            guard let row = value.objectValue, let used = row["utilization"]?.finiteDoubleValue, used >= 0,
                  let name = PlanUse.label(key) else { continue }
            let short = name == "five_hour"
            let family = short ? "" : name.dropFirst("seven_day".count).split(separator: "_").joined(separator: " ")
            let reset = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(row["resets_at"]?.stringValue)
            put(family + (short ? ".5h" : ".7d"), .window(name: family, minutes: short ? 300 : 10_080, used: used, reset: reset))
        }
        for row in JSONValue.objectArray(reply["limits"]) {
            guard let used = row["percent"]?.finiteDoubleValue, used >= 0 else { continue }
            let scope = row["scope"]?.objectValue
            let family = ["model", "surface"].compactMap { PlanUse.label(scope?[$0]?.objectValue?["display_name"]?.stringValue) }
                .joined(separator: " ")
            let kind = row["kind"]?.stringValue
            guard kind == "weekly_all" || kind == "session" || kind == "weekly_scoped" && !family.isEmpty else { continue }
            let short = kind == "session"
            let key = family.lowercased() + (short ? ".5h" : ".7d")
            guard fields[key] == nil else { continue }
            let reset = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(row["resets_at"]?.stringValue)
            put(key, .window(name: family, minutes: short ? 300 : 10_080, used: used, reset: reset))
        }
        if let extra = reply["extra_usage"]?.objectValue {
            if let enabled = extra["is_enabled"]?.boolValue { put("extra", .detail(enabled ? "Extra usage enabled" : "Extra usage off")) }
            if let used = money(extra["used_credits"]) {
                let unit = extra["currency"]?.stringValue == "USD" ? "US cents" : "minor currency units"
                var words = "Extra usage · \(used) \(unit) spent"
                if let cap = money(extra["monthly_limit"]) {
                    words += ", \(difference(cap, used)) left this month, reset time unknown"
                }
                put("private.extra", .detail(words))
            }
        }
        if let grants = reply["cedar_ember"]?.objectValue?["grants"]?.arrayValue {
            let credits = grants.compactMap { value -> PlanUse.Reset? in
                guard let row = value.objectValue, let left = row["resets_left"]?.strictInt, left >= 0 else { return nil }
                let status: String = switch row["usable_now"]?.boolValue {
                case true: "available"
                case false: "unavailable now"
                case nil: "status unknown"
                }
                let end = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(row["ends_at"]?.stringValue)
                return .init(title: title(row["label"]) + " (\(left) left)", status: status, expiry: end, neverExpires: false)
            }
            if grants.isEmpty || !credits.isEmpty {
                put("resets", .resets(count: grants.isEmpty ? 0 : nil, credits: credits))
            }
        }
    }
}
