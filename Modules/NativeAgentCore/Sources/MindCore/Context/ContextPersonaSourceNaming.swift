import Foundation
// Blueprint: | `ContextPersonaSourceNaming.swift` | Canonical persona document and scoped memory record locators |

public enum ContextPersonaSourceNaming {
    public static let owner = "nativeagent.persona"
    private static let recordMarker = "records/id:"

    public static func locatorPrefix(for personaID: ContextPersonaID) -> String {
        "persona/\(personaID.rawValue)/"
    }

    package static func scopedMemoryLocatorPrefix(for name: String?) -> String? {
        guard let name else { return nil }
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        return "memory-v2/personas/\(ContextStableID.digest(parts: [normalized]))/"
    }

    package static func memoryLocator(for recordID: String, personaName: String?) -> String {
        let prefix = scopedMemoryLocatorPrefix(for: personaName) ?? "memory-v2/shared/"
        return prefix + recordMarker + recordID
    }

    package static func memoryRecord(in locator: String) -> (prefix: Substring, id: Substring)? {
        guard let marker = locator.range(of: "/" + recordMarker) else { return nil }
        let scopeEnd = locator.index(after: marker.lowerBound)
        return (locator[..<scopeEnd], locator[marker.upperBound...])
    }
}
