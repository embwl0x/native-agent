import NativeAgentShared
import PersistenceCore
// Blueprint: | `ICloudChatFileAccessPolicy+ApprovalJSON.swift` | Core JSON projection of the phone chat file-access ceiling. |

extension ICloudChatFileAccessPolicy.Ceiling {
    /// The filed approval carries the complete ceiling; the shared transport type stays free of Core's JSON model.
    var jsonValue: JSONValue { .object(["modes": .array(modes.map(JSONValue.string))]) }
}
