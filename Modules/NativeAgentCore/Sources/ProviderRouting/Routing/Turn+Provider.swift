import NativeAgentShared
import Foundation
import NativeAgentCore
// Blueprint: | `Turn+Provider.swift` | `Turn` part ProviderRouting owns: the per-turn provider/model choice |

private enum ProviderChoicePart: TurnPart { static let unset: ProviderTurnChoice? = nil }

private enum ModelSurfacePart: TurnPart { static let unset: (turn: String, surface: String)? = nil }

extension Turn {
    package var modelSurface: String? {
        get {
            guard let bound = self[ModelSurfacePart.self], bound.turn == id else { return nil }
            return bound.surface
        }
        set { self[ModelSurfacePart.self] = newValue.map { (id, $0) } }
    }

    public var providerChoice: ProviderTurnChoice? {
        get { self[ProviderChoicePart.self] }
        set { self[ProviderChoicePart.self] = newValue }
    }
}

extension LLMCall {
    var modelSurface: String { conversationRequest ? turn?.modelSurface ?? surface : surface }
}
