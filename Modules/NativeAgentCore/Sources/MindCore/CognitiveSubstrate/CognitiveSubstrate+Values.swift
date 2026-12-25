import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+Values.swift` | `CognitiveSubstrate`: the marks the app's own machinery leaves in saved text, stable ids and saved values read back |

extension CognitiveSubstrate {

    func isOperationalSubconsciousNoise(_ lower: String) -> Bool {
        containsAny(lower, [
            "cognition_microcycle",
            "cognitive_microcycle",
            "context.snapshot",
            "ctx-snapshot",
            "turncontext",
            "rejectmemoryproposal",
            "memoryproposal rejected",
            "ios rejectmemoryproposal",
            "toolobservation",
            "tool observation",
            "bridge-passthrough",
            "provider path is live",
            "re-check high-pressure cognitive state",
        ])
    }

    nonisolated func containsAny(_ text: String, _ needles: [String]) -> Bool {
        needles.contains { text.contains($0) }
    }

    func strippingPrefix(_ prefix: String, from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix(prefix.lowercased()) else { return trimmed }
        return String(trimmed.dropFirst(prefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func stableArtifactID(_ key: String) -> UUID {
        UUID(uuidString: "00000000-0000-0000-0000-\(stableDigest(key))") ?? dependencies.makeUUID()
    }

    func stableDigest(_ text: String) -> String {
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(format: "%012llu", hash % 1_000_000_000_000)
    }

    func dateValue(_ value: JSONValue?) -> Date? {
        guard let seconds = value?.numberValue(coercingStrings: false, finiteOnly: true) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    func uuidValue(_ value: JSONValue?) -> UUID? {
        guard let raw = value?.stringValue else { return nil }
        return UUID(uuidString: raw)
    }

    func unique(_ ids: [UUID]) -> [UUID] {
        var seen: Set<UUID> = []
        var out: [UUID] = []
        for id in ids where seen.insert(id).inserted {
            out.append(id)
        }
        return out
    }

    func capsuleSignalText(_ text: String, maxCharacters: Int) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let userMessageRange = cleaned.range(of: "User message:", options: [.caseInsensitive, .backwards]) {
            cleaned = String(cleaned[userMessageRange.upperBound...])
        }
        cleaned = cleaned.replacingOccurrences(
            of: "[Telegram voice message]\nTranscript:",
            with: "",
            options: [.caseInsensitive]
        )
        cleaned = cleaned.replacingOccurrences(
            of: "[Telegram voice message] Transcript:",
            with: "",
            options: [.caseInsensitive]
        )
        if let contextStart = cleaned.range(of: "[Telegram reply context]", options: [.caseInsensitive]),
           let contextEnd = cleaned.range(of: "[/Telegram reply context]", options: [.caseInsensitive]),
           contextStart.lowerBound < contextEnd.upperBound {
            cleaned.removeSubrange(contextStart.lowerBound..<contextEnd.upperBound)
        } else if cleaned.range(of: "[Telegram reply context]", options: [.caseInsensitive]) != nil {
            return ""
        }
        cleaned = cleaned.replacingOccurrences(
            of: "\\s+",
            with: " ",
            options: [.regularExpression]
        )
        return capsuleLineText(cleaned, maxCharacters: maxCharacters)
    }

    func isUsefulCapsuleSignalText(_ text: String) -> Bool {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalized.isEmpty else { return false }
        if normalized.contains("[telegram reply context]")
            || normalized.contains("[/telegram reply context]") {
            return false
        }
        if normalized.hasPrefix("the user replied to telegram message")
            || normalized.hasPrefix("the user replied to a prior message") {
            return false
        }
        return true
    }

}
