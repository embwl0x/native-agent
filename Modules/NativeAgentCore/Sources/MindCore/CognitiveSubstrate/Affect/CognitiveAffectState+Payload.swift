import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitiveAffectState+Payload.swift` | Checked affect and named-feeling payload codec |

extension CognitiveAffectState {
    func toJSON(
        lastUserPresenceAt: Date? = nil,
        lastWarmPresenceAt: Date? = nil
    ) -> JSONValue {
        var object: [String: JSONValue] = [
            "arousal": .double(arousal),
            "uncertainty": .double(uncertainty),
            "taskPressure": .double(taskPressure),
            "socialWarmth": .double(socialWarmth),
            "updatedAt": .double(updatedAt.timeIntervalSince1970),
        ]
        if lived > 0 {
            object["lived"] = Int64(exactly: lived).map(JSONValue.int) ?? .string(String(lived))
        }
        if let foldedReactions, !foldedReactions.isEmpty {
            object["foldedReactions"] = .object(Dictionary(uniqueKeysWithValues: foldedReactions.map {
                (String($0.key), .object($0.value))
            }))
        }
        if let chosenRegister { object["chosenRegister"] = chosenRegister.payload }
        if let namedFeeling { object["namedFeeling"] = namedFeeling.payload }
        if let lastUserPresenceAt {
            object["lastUserPresenceAt"] = .double(lastUserPresenceAt.timeIntervalSince1970)
        }
        if let lastWarmPresenceAt {
            object["lastWarmPresenceAt"] = .double(lastWarmPresenceAt.timeIntervalSince1970)
        }
        return .object(object)
    }
}

extension CognitiveAffectState.NamedFeeling {
    init?(payload: JSONValue) {
        guard let fields = payload.objectValue,
              let rawName = fields["name"]?.stringValue, let name = Name(rawValue: rawName),
              let strength = fields["strength"]?.numberValue(coercingStrings: false, finiteOnly: true),
              (Self.retentionFloor...0.65).contains(strength),
              let at = fields["at"]?.numberValue(coercingStrings: false, finiteOnly: true) else { return nil }
        self.init(name: name, strength: strength, at: Date(timeIntervalSince1970: at))
    }

    var payload: JSONValue { .object([
        "name": .string(name.rawValue), "strength": .double(strength), "at": .double(at.timeIntervalSince1970),
    ]) }
}
