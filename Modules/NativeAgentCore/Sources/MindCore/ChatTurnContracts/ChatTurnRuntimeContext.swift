// Blueprint: | `ChatTurnRuntimeContext.swift` | The provider route and model held by the active turn |

public enum ChatTurnRuntimeContext {
    public struct Active: Sendable {
        public let model: String
        public let surface: String
        public let personaID: String?
        public let providerID: String?
        public init(
            model: String,
            surface: String,
            personaID: String? = nil,
            providerID: String? = nil
        ) {
            self.model = model
            self.surface = surface
            self.personaID = personaID
            self.providerID = providerID
        }
    }
}
