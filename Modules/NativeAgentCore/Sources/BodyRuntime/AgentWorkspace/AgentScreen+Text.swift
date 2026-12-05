import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
import MacNerves
import NativeAgentShared
// Blueprint: | `AgentScreen+Text.swift` | Shape shared room text and failure evidence |

extension AgentScreen {
    static func readFailure(_ error: any Error, reason: String, remedy: JSONValue) -> String {
        let typed = error as? ToolFailureError, sense = error as? SenseFailure
        let cancelled = error is CancellationError || typed?.status == .cancelled || sense?.code == "cancelled"
        var fields: [String: JSONValue] = [
            "status": .string(cancelled ? "cancelled" : "failed"),
            "reason": .string(reason),
            "detail": .string(typed?.message ?? sense?.message ?? error.localizedDescription),
            "effects": .string(typed?.effects.rawValue ?? "unknown"), "remedy": remedy,
        ]
        if let typed {
            fields.merge(typed.failureEvidence(defaultCode: reason)) { prior, owned in owned == .null ? prior : owned }
        }
        if let sense {
            fields.merge(sense.failureEvidence()) { prior, owned in owned == .null ? prior : owned }
        }
        if cancelled, typed?.nextCall == nil, typed?.tap == nil, sense?.remedy == nil {
            fields["remedy"] = Repair.terminal(instruction: "Do not repeat the cancelled read automatically.")
        }
        if let hint = (error as? LocalizedError)?.recoverySuggestion { fields["hint"] = .string(hint) }
        return failureFace(.object(fields))
    }

    static func failureFace(_ value: JSONValue) -> String {
        let evidence: JSONValue
        if case .object(let fields) = value {
            let keys: Set<String> = ["status", "reason", "failure_code", "error_code", "code", "detail", "message", "error",
                "effects", "remedy", "fix", "hint", "owner", "next_call", "tap", "not_run_status", "provenance",
                "recovery_hint", "argument_path", "accepted", "connected", "needs", "needs_input", "needs_authentication",
                "gaps", "unresponsive_engines", "total_is_complete"]
            evidence = .object(fields.filter { keys.contains($0.key) && $0.value != .null })
        } else { evidence = value }
        return UntrustedText.neutralized((try? evidence.serialize(pretty: false)) ?? String(describing: evidence))
    }

    static func failureReason(_ error: String) -> String {
        UntrustedText.neutralized(error)
    }

    static func age(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, let whole = Int(exactly: seconds.rounded(.towardZero)) else { return "invalid age" }
        let s = max(0, whole)
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 3 * 3600 { return "\(s / 3600)h\((s % 3600) / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }

    static func firstLine(_ text: String) -> String {
        (plainLines(text).first ?? "").replacingOccurrences(of: "\"", with: "'")
    }

    static func plainLines(_ text: String) -> [String] {
        var body = text
        while let fence = body.range(of: #"```[^\n]*\n[\s\S]*?(```|$)"#, options: .regularExpression) {
            let first = body[fence].split(whereSeparator: \.isNewline).dropFirst()
                .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("```") }
            body.replaceSubrange(fence, with: "\n" + (first.map { "code: " + clip($0.replacingOccurrences(of: "`", with: "'"), 60) } ?? "code") + "\n")
        }
        return body.split(whereSeparator: \.isNewline).compactMap { raw -> String? in
            var line = String(raw)
            for (pattern, template) in [
                (#"^\s*(#{1,6}|>+)\s*"#, ""),
                (#"^\s*([-*+•]|\d{1,3}[.)])\s+"#, ""),
                (#"^\s*([-*_|:]\s*){3,}$"#, ""),
                (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),
                (#"(\*\*|__|~~|`+)"#, ""),
                (#"(?<![\w*])[*_](?=\S)([^*_\n]*?\S)[*_](?![\w*])"#, "$1"),
                (#"^\s*([-*+•]|\d{1,3}[.)])\s+"#, ""),
            ] { line = line.replacingOccurrences(of: pattern, with: template, options: .regularExpression) }
            line = UntrustedText.neutralized(line.trimmingCharacters(in: .whitespaces))
            return line.contains(where: { $0.isLetter || $0.isNumber }) ? line : nil
        }
    }

    static func sentence(_ text: String) -> String {
        let flat = plainLines(text).joined(separator: " ")
        var said = "", rest = Substring(flat)
        while said.count < 16, !rest.isEmpty {
            let end = rest.range(of: #"[.!?:](\s|$)"#, options: .regularExpression)
            said += (said.isEmpty ? "" : " ") + (end.map { rest[..<$0.upperBound] } ?? rest).trimmingCharacters(in: .whitespaces)
            rest = end.map { rest[$0.upperBound...] } ?? ""
        }
        if said.isEmpty { return text }
        return said.hasSuffix(":") ? String(said.dropLast()) : said
    }

    package static func clip(_ text: String, _ limit: Int) -> String {
        clip(text, limit) {}
    }

    static func clip(_ text: String, _ limit: Int, onCut: () -> Void) -> String {
        let flat = text.split(whereSeparator: \.isNewline).map { UntrustedText.neutralized(String($0)) }.joined(separator: " ")
        guard flat.count > limit else { return flat }
        onCut()
        var cut = String(flat.prefix(limit - 1))
        if let space = cut.lastIndex(of: " "), cut.distance(from: space, to: cut.endIndex) < 16 { cut = String(cut[..<space]) }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }

    static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text + " " : text + String(repeating: " ", count: width - text.count)
    }


    static func humanTitle(_ raw: String, agentName: String?) -> (title: String, who: String?) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines), who: String?
        if text.hasPrefix("[from: "), let end = text.range(of: ", via bridge]") {
            let label = String(text[text.index(text.startIndex, offsetBy: 7)..<end.lowerBound])
            who = label.prefix(1).uppercased() + label.dropFirst()
            text = String(text[end.upperBound...])
        }
        let greeting = (agentName ?? "").lowercased()
        var words = text.split(whereSeparator: \.isWhitespace)[...]
        if words.count > 2, ["—", "-", "–"].contains(words[words.startIndex + 1]) { words = words.dropFirst(2) }
        words = words.drop { !greeting.isEmpty && ($0.lowercased().hasPrefix(greeting) || ["—", "-", "–"].contains($0)) }
        var title = ""
        for word in words {
            let next = title.isEmpty ? String(word) : title + " " + word
            if next.count > 56 { break }
            title = next
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;—-"))
        return (title.isEmpty ? "Conversation" + (who.map { " with " + $0 } ?? "") : title, who)
    }

    static func when(_ date: Date, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let calendar = Calendar.current
        formatter.dateFormat = "ha"
        let hour = formatter.string(from: date).lowercased()
        if calendar.isDate(date, inSameDayAs: now) { return "today " + hour }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "yesterday " + hour }
        formatter.dateFormat = now.timeIntervalSince(date) < 6 * 86400 ? "EEE" : "MMM d"
        return formatter.string(from: date) + " " + hour
    }

    static func disambiguate(_ titles: [String], who: [String?], at: [Date?]) -> [String] {
        let counts = Dictionary(titles.map { ($0, 1) }, uniquingKeysWith: +)
        var result = titles.indices.map { i in
            counts[titles[i], default: 0] < 2 ? titles[i]
                : ([titles[i]] + [who[i], at[i].map { when($0) }].compactMap { $0 }).joined(separator: " · ")
        }
        let still = Dictionary(result.map { ($0, 1) }, uniquingKeysWith: +)
        var seen: [String: Int] = [:]
        for i in result.indices where still[result[i], default: 0] > 1 {
            let title = result[i]
            let n = (seen[title] ?? 0) + 1
            seen[title] = n
            result[i] = title + " (\(n))"
        }
        return result
    }
}
