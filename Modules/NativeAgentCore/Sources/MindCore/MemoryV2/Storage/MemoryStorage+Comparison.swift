import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Comparison.swift` | `MemoryStorage`: comparison keys, scope, epochs and polarity |

extension MemoryStorage {
    enum ComparisonMode { case recall, canonical, proposal }

    static func comparisonKey(_ content: String, mode: ComparisonMode) -> String {
        var text = content
        if mode == .proposal {
            text = text.replacingOccurrences(of: #"(?i)\b(?:a|an|the)\s+"#, with: "", options: .regularExpression)
        }
        if mode == .canonical {
            text = text.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
        }
        text = text.lowercased().replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return mode == .canonical ? text.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,;:\"'` ")) : text
    }

    static func semanticDuplicate(
        _ left: String, _ right: String, similarity: Double
    ) -> Bool {
        guard left.utf8.count <= embeddingWindowBytes, right.utf8.count <= embeddingWindowBytes else { return false }
        return similarity >= memoryNearVerbatimSimilarity && sameQuantityAndNegation(left, right)
    }

    static let embeddingWindowBytes = 126

    static func sameQuantityAndNegation(_ old: String, _ new: String) -> Bool {
        func matches(_ pattern: String, in text: String) -> [String] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
            let ns = text as NSString
            return regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
                .map { ns.substring(with: $0.range).lowercased().replacingOccurrences(of: "’", with: "'") }
        }
        let digits = #"[0-9]+"#
        let negations = #"\b(?:no\s+longer|not|never|cannot)\b|n['’]t\b"#
        return matches(digits, in: old) == matches(digits, in: new)
            && matches(negations, in: old).count == matches(negations, in: new).count
    }

    static func disclosureScopeKey(personaId: String, metadata: JSONValue?) -> String {
        let persona = personaId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var tags: [String] = []
        if case .object(let object)? = metadata, case .array(let values)? = object["tags"] {
            tags = values.compactMap { if case .string(let tag) = $0 { return tag }; return nil }
        }
        guard let classification = MemoryRecordDisclosurePolicy.classify(
            personaID: personaId, status: "active", lifecycle: nil, tags: tags, metadata: metadata
        ) else { return "\(persona)|undisclosable" }
        return "\(persona)|\(classification.privacy.rawValue)|" + classification.permittedSurfaces.sorted().joined(separator: ",")
    }

    static func comparableEpochs(_ left: String?, _ right: String?) -> Bool {
        guard let left, let right, !left.isEmpty, !right.isEmpty else { return false }
        return left == right
    }
}
