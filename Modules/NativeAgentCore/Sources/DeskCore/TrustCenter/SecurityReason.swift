import Foundation
// Blueprint: | `SecurityReason.swift` | Typed security refusal reasons |

public struct SecurityReason: Codable, Sendable, Equatable {
    public enum Kind: String, Sendable { case cause, note, autonomy, origin }
    public var kind: Kind
    public var sentence: String

    public init(_ kind: Kind, _ sentence: String) {
        self.kind = kind
        self.sentence = sentence
    }

    // Reasons persist as strings; only this boundary reads prefixes, while live decisions carry their kind.
    public var persistedValue: String { "\(kind.rawValue): \(sentence)" }

    public init(persistedValue: String) {
        let parts = persistedValue.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, let kind = Kind(rawValue: parts[0]) {
            self.init(kind, parts[1].trimmingCharacters(in: .whitespaces))
        } else {
            self.init(.cause, persistedValue)
        }
    }

    public init(from decoder: Decoder) throws {
        self.init(persistedValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(persistedValue)
    }

    public static func firstCause(in reasons: [Self]) -> String {
        reasons.last { $0.kind == .cause }?.sentence ?? "Security policy evaluated this action."
    }
}
