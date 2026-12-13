import PersistenceCore
import DeskCore
// Blueprint: | `DrivenAgentLaunch.swift` | Driven-agent launch admission: authorized program or refusal receipt |

enum DrivenAgentLaunch: Sendable {
    struct Program: Sendable {
        let permission: DrivenAgentLaunchPermission
        let executable: String
        let arguments: [String]
        var receipt: JSONValue {
            .object(["permission": .string(permission == .fullMac ? "full_mac" : "restricted")])
        }
    }
    case admitted(Program)
    case refused(JSONValue)

    static func refusal(_ reason: String, remedy: JSONValue? = nil) -> Self {
        var result: [String: JSONValue] = ["status": .string("failed"), "reason": .string("launch_blocked"),
            "sent": .bool(false), "ran": .bool(false), "completed": .bool(false),
            "detail": .string("Nothing was launched: \(reason).")]
        if let remedy { result["remedy"] = remedy }
        return .refused(.object(result))
    }

    var receipt: JSONValue {
        switch self {
        case .admitted(let program): return program.receipt
        case .refused(let result): return result
        }
    }
}
