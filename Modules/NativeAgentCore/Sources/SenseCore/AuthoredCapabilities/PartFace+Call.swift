import PersistenceCore
import NativeAgentShared
// Blueprint: | `PartFace+Call.swift` | Face call input projection |

extension PartFace.Call {
    public var input: [String: JSONValue] {
        ["action": .string(action), "args": .object(args.mapValues(JSONValue.init))]
    }
}
