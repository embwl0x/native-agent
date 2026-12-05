import Foundation
import NativeAgentCore
// Blueprint: | `Turn+Bots.swift` | `Turn` part standing bots own: the authenticated event a helper run answers |

private enum BotEventProvenancePart: NativeAgentCore.TurnPart { static let unset: BotEventProvenance? = nil }

extension Turn {
    public var botEventProvenance: BotEventProvenance? {
        get { self[BotEventProvenancePart.self] }
        set { self[BotEventProvenancePart.self] = newValue }
    }
}
