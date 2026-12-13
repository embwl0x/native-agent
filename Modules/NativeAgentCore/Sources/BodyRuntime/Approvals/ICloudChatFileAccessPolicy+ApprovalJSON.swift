import NativeAgentShared
import PersistenceCore
// Blueprint: | `ICloudChatFileAccessPolicy+ApprovalJSON.swift` | Core JSON projection of the phone chat file-access ceiling. |

extension ICloudChatFileAccessPolicy.Ceiling {
    var jsonValue: JSONValue { .object(["modes": .array(modes.map(JSONValue.string))]) }
}
