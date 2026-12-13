import Foundation
// Blueprint: | `TrimmedText.swift` | `trimmedNonEmpty` on `String` and `String?`: whitespace and newlines trimmed, nil when nothing is left |

extension String {
    public var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension Optional where Wrapped == String {
    public var trimmedNonEmpty: String? {
        flatMap { $0.trimmedNonEmpty }
    }
}
