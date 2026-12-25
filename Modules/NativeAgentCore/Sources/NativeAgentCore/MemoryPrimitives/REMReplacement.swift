import Foundation

// Blueprint: | `REMReplacement.swift` | The words a night's lesson takes the place of, bound to their source, and how a review says them; with none recorded it says nothing |

public struct REMReplacement: Codable, Sendable, Equatable {
    public let source: String
    public let text: String

    public init(source: String, text: String) {
        self.source = source
        self.text = text
    }

    public static func describe(_ replacement: Self?) -> String? {
        guard let replacement,
              !replacement.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !replacement.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return "In place of: “\(replacement.text)”"
    }
}
