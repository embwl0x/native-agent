import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `HeardTo+Recorded.swift` | Where a spoken answer was cut short (`HeardTo`) as a saved user message carries it, secrets taken out before it is kept, and the lines the agent is told above that message: what the user held, how far they had heard and the draft they edited |

extension HeardTo {
    static func recorded(in metadata: [String: JSONValue]?) -> HeardTo? {
        metadata?[key].flatMap { try? $0.decoded(as: HeardTo.self) }
    }

    static func toldAbove(_ hand: InHand?, _ heard: HeardTo?, revision: String?) -> String? {
        let lines = [hand?.told, heard?.told, revision].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    var withoutSecrets: HeardTo { HeardTo(answer: answer, heard: ChatSecretRedactor.redactText(words), cutIn: cutIn) }
}
