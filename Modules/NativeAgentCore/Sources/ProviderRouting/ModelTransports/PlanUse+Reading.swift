import CoreFoundation
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PlanUse+Reading.swift` | Independent plan fields from API and subscription headers and Codex stream frames, and checked decimal amounts for provider receipts |

extension PlanUse {
    struct Reading: Sendable {
        let at: Date
        let request: String?
        init(at: Date = Date(), request: String? = nil) { self.at = at; self.request = request }
        var fields: [String: Fact] = [:]

        mutating func put(_ key: String, _ value: Fact.Value) {
            fields[key] = .init(value: value, at: at, request: request)
        }

        mutating func window(_ key: String, id: String = "", family: String, minutes: Double?, used: Double?, reset: Double?) {
            guard let used, used.isFinite, used >= 0 else { return }
            let span = minutes.flatMap { Int(exactly: $0) }.flatMap { $0 > 0 ? $0 : nil }
            let end = reset.flatMap { (1...253_402_300_799).contains($0) ? Date(timeIntervalSince1970: $0) : nil }
            let meter = id.lowercased().replacingOccurrences(of: "_", with: "-")
            let name = meter == "codex" ? "" : family
            let label = span == nil ? (name + " " + key).trimmingCharacters(in: .whitespaces) : name
            put((meter == "codex" ? "" : meter) + "." + key, .window(name: label, minutes: span, used: used, reset: end))
        }

        mutating func credits(_ values: [String: Any]) {
            if let has = flag(values["has_credits"]) { put("available", .available(has)) }
            if let unlimited = flag(values["unlimited"]) { put("unlimited", .unlimited(unlimited)) }
            if let balance = amount(values["balance"]) { put("balance", .balance(balance)) }
            if let paying = flag(values["using_credits"]) { put("paying", .paying(paying)) }
        }
    }

    static func label(_ raw: Any?) -> String? {
        guard let name = raw as? String, !name.isEmpty, name.utf8.count <= 64,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || " ._-".contains($0)) }) else { return nil }
        return name
    }

    private static func scalar(_ raw: Any?) -> String? {
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.stringValue }
        return raw as? String
    }

    static func number(_ raw: Any?) -> Double? {
        guard let value = scalar(raw).flatMap(Double.init), value.isFinite else { return nil }
        return value
    }

    static func amount(_ raw: Any?) -> String? {
        guard let text = scalar(raw), text.utf8.count <= 64,
              text.wholeMatch(of: /[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]{1,3})?/) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN,
              value >= 0 else { return nil }
        let mantissa = text.prefix { $0 != "e" && $0 != "E" }
        guard mantissa.filter(\.isNumber).drop(while: { $0 == "0" }).count <= 38 else { return nil }
        if value == 0, mantissa.contains(where: { "123456789".contains($0) }) { return nil }
        return NSDecimalNumber(decimal: value).stringValue
    }

    static func flag(_ raw: Any?) -> Bool? {
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
        guard let text = raw as? String else { return nil }
        switch text.lowercased() {
        case "true", "1": return true
        case "false", "0": return false
        default: return nil
        }
    }

    private static func delay(_ raw: String?, at: Date) -> Date? {
        guard let raw else { return nil }
        var rest = raw[...]
        var seconds = 0.0
        while let part = rest.prefixMatch(of: /([0-9]+(?:\.[0-9]+)?)(ms|s|m|h|d)/) {
            guard let value = Double(part.1) else { return nil }
            let scale: Double = switch part.2 {
            case "ms": 0.001
            case "s": 1
            case "m": 60
            case "h": 3600
            default: 86400
            }
            seconds += value * scale
            rest = rest[part.range.upperBound...]
        }
        return rest.isEmpty && seconds > 0 && seconds < 253_402_300_799 - at.timeIntervalSince1970 ? at.addingTimeInterval(seconds) : nil
    }

    static func read(_ answer: HTTPURLResponse, root: URL) -> String? {
        guard let provider = LLMCallTraceRecorder.requestRecorded?.withLock({ $0.plan?.provider }) else { return nil }
        var reading = Reading(request: LLMCallTraceRecorder.requestRecorded?.withLock { $0.requestID })
        func header(_ field: String) -> String? { answer.value(forHTTPHeaderField: field) }
        if provider == "anthropic_oauth_direct" {
            for (key, span) in [("5h", 300.0), ("7d", 10_080.0)] {
                let start = "anthropic-ratelimit-unified-\(key)-"
                reading.window(key, family: "", minutes: span, used: number(header(start + "utilization")).map { $0 * 100 },
                               reset: number(header(start + "reset")))
            }
            if let plan = label(header("anthropic-ratelimit-unified-plan-type")) { reading.put("plan", .plan(plan)) }
            if let paid = flag(header("anthropic-ratelimit-unified-using-overage")) { reading.put("paying", .paying(paid)) }
        } else if provider == "anthropic" || provider == "openai" {
            let claude = provider == "anthropic"
            let kinds = claude ? ["requests", "tokens", "input-tokens", "output-tokens"] : ["requests", "tokens"]
            for kind in kinds {
                let base = claude ? "anthropic-ratelimit-\(kind)-" : "x-ratelimit-"
                let remaining = header(base + (claude ? "remaining" : "remaining-" + kind))
                guard let remaining, let count = Int(remaining), count >= 0 else { continue }
                let raw = header(base + (claude ? "reset" : "reset-" + kind))
                let reset = claude ? NativeTimestampFormat.parseOptionalISO8601FractionalFirst(raw) : delay(raw, at: reading.at)
                let words = "\(count) " + kind.replacingOccurrences(of: "-", with: " ") + " left"
                reading.put("rate." + kind, .detail(words + (reset == nil ? ", reset unknown" : ", resets"), until: reset))
            }
        } else if provider == "openai_oauth_direct" {
            for case let field as String in answer.allHeaderFields.keys {
                let lower = field.lowercased()
                for key in ["primary", "secondary"] {
                    let suffix = "-\(key)-used-percent"
                    guard lower.hasPrefix("x-"), lower.hasSuffix(suffix),
                          let id = label(String(lower.dropFirst(2).dropLast(suffix.count))) else { continue }
                    let start = "x-\(id)-\(key)-"
                    let family = label(header("x-\(id)-limit-name")) ?? id
                    reading.window(key, id: id, family: family, minutes: number(header(start + "window-minutes")),
                                   used: number(header(field)), reset: number(header(start + "reset-at")))
                }
            }
            if let plan = label(header("x-codex-plan-type")) { reading.put("plan", .plan(plan)) }
            var credits: [String: Any] = [:]
            for key in ["has_credits", "unlimited", "balance", "using_credits"] {
                credits[key] = header("x-codex-credits-" + key.replacingOccurrences(of: "_", with: "-"))
            }
            if let paid = header("x-codex-using-credits") { credits["using_credits"] = paid }
            reading.credits(credits)
        }
        if !(200..<300).contains(answer.statusCode) { reading.fields["paying"] = nil }
        return heard(reading.fields, root: root)
    }

    static func read(_ event: [String: Any], root: URL) -> String? {
        guard LLMCallTraceRecorder.requestRecorded?.withLock({ $0.plan?.provider }) == "openai_oauth_direct" else { return nil }
        var reading = Reading(request: LLMCallTraceRecorder.requestRecorded?.withLock { $0.requestID })
        let limits = event["rate_limits"] as? [String: Any] ?? [:]
        let id = label(event["limit_id"]) ?? label(event["metered_limit_name"]) ?? "codex"
        let family = label(event["metered_limit_name"]) ?? id
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any] else { continue }
            let reset = number(window["reset_at"]) ?? number(window["reset_after_seconds"]).map { reading.at.timeIntervalSince1970 + $0 }
            reading.window(key, id: id, family: family, minutes: number(window["window_minutes"]),
                           used: number(window["used_percent"]), reset: reset)
        }
        if let plan = label(event["plan_type"]) { reading.put("plan", .plan(plan)) }
        var credits = event["credits"] as? [String: Any] ?? [:]
        if let paid = event["using_credits"] { credits["using_credits"] = paid }
        reading.credits(credits)
        return heard(reading.fields, root: root)
    }
}
