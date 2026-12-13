import Foundation
import NativeAgentCore
// Blueprint: | `Turn+Bots.swift` | `Turn` part standing bots own: the authenticated event a helper run answers and which helper is working: a standing run, a helper's conversation or a line running as it |

private enum BotEventProvenancePart: NativeAgentCore.TurnPart { static let unset: BotEventProvenance? = nil }
private enum LineHelperPart: NativeAgentCore.TurnPart { static let unset: BotDefinition? = nil }

extension Turn {
    public var botEventProvenance: BotEventProvenance? {
        get { self[BotEventProvenancePart.self] }
        set { self[BotEventProvenancePart.self] = newValue }
    }

    var lineHelper: BotDefinition? {
        get { self[LineHelperPart.self] }
        set { self[LineHelperPart.self] = newValue }
    }

    var workingHelper: BotDefinition? { standingBot ?? botContract?.definition ?? lineHelper }
}
