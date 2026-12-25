import Foundation
// Blueprint: | `ReplyInfluence.swift` | Saved reply inputs and expressive documents |

public enum ReplyInfluence: String, CaseIterable, Sendable {
    case voice, feelings, associations

    package var title: String {
        switch self {
        case .voice: "My own voice"
        case .feelings: "How I feel"
        case .associations: "What comes to mind"
        }
    }

    package var key: String { "reply." + rawValue }
    package static let expressive: Set<String> = ["SOUL", "VOICE", "GROWTH"]

    package static func migrate(_ defaults: UserDefaults) {
        let old = "cognitiveSubstrateCapsuleEnabled"
        guard let saved = defaults.object(forKey: old) else { return }
        for part in [Self.feelings, .associations] where defaults.object(forKey: part.key) == nil {
            defaults.set(saved, forKey: part.key)
        }
        defaults.removeObject(forKey: old)
    }

    package func enabled(_ defaults: UserDefaults = .standard) -> Bool {
        Self.migrate(defaults)
        return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }
}
