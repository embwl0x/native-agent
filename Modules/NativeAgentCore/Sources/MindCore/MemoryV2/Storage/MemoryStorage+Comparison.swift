import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Comparison.swift` | `MemoryStorage`: the key two texts share when their words are the same, and disclosure scope |

extension MemoryStorage {
    static func sameWordsKey(_ content: String) -> String {
        var text = content.lowercased().replacingOccurrences(of: "[‘’]", with: "'", options: .regularExpression)
            .replacingOccurrences(of: "[“”]", with: "\"", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, ".!?…,;:\"'` ".contains(last) { text.removeLast() }
        return text.precomposedStringWithCanonicalMapping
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
}
