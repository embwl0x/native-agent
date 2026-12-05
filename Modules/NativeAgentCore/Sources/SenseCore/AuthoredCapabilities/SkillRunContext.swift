import PersistenceCore
import Foundation
// Blueprint: | `SkillRunContext.swift` | Hand-back refusal for authored program runs |

/// Validation hands requests back without filing a card or opening a macOS permission prompt.
public enum SkillRunContext {
    /// Throwing-only filing points hand requests back instead of filing cards.
    public struct HandBack: Error, LocalizedError {
        public let why: String
        public init(_ why: String) { self.why = why }
        public var errorDescription: String? { SkillRunContext.detail(why) }
    }

    public static func handBack(_ why: String) -> JSONValue {
        .object(["status": .string("not_run"), "reason": .string("would_card"), "not_run_status": .string("would_card"),
                 "effects": .string("none"), "detail": .string(detail(why))])
    }

    static func detail(_ why: String) -> String {
        "This step would ask the user (\(why)), and a skill never files a card: it was not run "
            + "and nothing was filed. Do it yourself as its own app call if you still want it."
    }
}
