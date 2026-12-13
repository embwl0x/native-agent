import Foundation
import PersistenceCore

// Blueprint: | `ActivityTitleRedaction.swift` | `ActivityTitleRedaction.redact`: the source boundary that removes secrets before titles enter spans or disk |

public enum ActivityTitleRedaction {
    public static let maxTitleChars = 200

    public static let redactedPlaceholder = "[redacted]"

    public static func redact(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        switch MacScreenViewTextRedaction.redactedLegendString(trimmed, valueChars: maxTitleChars) {
        case .string(let clean):
            return String(clean.prefix(maxTitleChars))
        default:
            return redactedPlaceholder
        }
    }
}
