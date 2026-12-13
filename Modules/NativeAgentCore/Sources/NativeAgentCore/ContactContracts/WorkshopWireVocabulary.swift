import Foundation

// Blueprint: | `WorkshopWireVocabulary.swift` | The `workshop` surface spelling and trimmed event-kind matching |



public enum WorkshopSurfaceVocabulary {
    public static let canonical = "workshop"

    public static func isWorkshopSurface(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == canonical
    }
}


public enum ExecutionEventVocabulary {
    public static func matches(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.trimmingCharacters(in: .whitespacesAndNewlines) == rhs.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
