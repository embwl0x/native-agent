import Foundation
import NativeAgentCore
// Blueprint: | `InlineInteractionModelOverride.swift` | `InlineInteractionModelOverride` enum; `binding` |

public enum InlineInteractionModelOverride {
    public struct Binding: Sendable, Equatable {
        public var group: String
        public var providerID: String
        public var model: String
        public var drivesTurn: Bool

        public init(group: String, providerID: String, model: String, drivesTurn: Bool = false) {
            self.group = group
            self.providerID = providerID
            self.model = model
            self.drivesTurn = drivesTurn
        }
    }

    public static func binding(turn: Turn?, forGroup group: String) -> Binding? {
        guard let current = turn?.modelOverride, current.group == group, !current.providerID.isEmpty else {
            return nil
        }
        return current
    }
}
