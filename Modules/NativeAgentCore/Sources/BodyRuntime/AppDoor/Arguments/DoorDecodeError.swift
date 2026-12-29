import NativeAgentCore
// Blueprint: | `DoorDecodeError.swift` | Argument decoding failure evidence |

struct DoorDecodeError: Error {
    let path: String
    let accepted: String
    var message: String? = nil

    var failure: ToolFailureError {
        ToolFailureError(message ?? "\(path.hasPrefix("$") ? "args" + path.dropFirst() : path) must be \(accepted). Nothing ran.", argumentPath: path, accepted: accepted,
                         effects: .none, code: "invalid_arguments", status: .refused)
    }
}
