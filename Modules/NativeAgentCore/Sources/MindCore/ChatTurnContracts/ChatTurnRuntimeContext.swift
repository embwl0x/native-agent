// Blueprint: | `ChatTurnRuntimeContext.swift` | The provider route and model held by the active turn |

/// Introspection reads the live turn route, which may differ from configuration. Outside a turn it reads the configured route.
public enum ChatTurnRuntimeContext {
    public struct Active: Sendable {
        public let model: String
        public let surface: String
        public let personaID: String?
        /// Keep admitted transport separate from model-family inference because transports can expose overlapping model names.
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
