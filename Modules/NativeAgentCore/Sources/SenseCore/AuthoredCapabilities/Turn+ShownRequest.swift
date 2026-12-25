import NativeAgentCore
// Blueprint: | `Turn+ShownRequest.swift` | `ShownRequest`: the request an alert showed, its id and the fingerprint made with its words; the turn of a press on that alert holds it, and `ApprovalInbox.resolve` compares it once, under the lock that writes the decision |

public struct ShownRequest: Sendable, Equatable {
    public let id: String
    public let digest: String
    public init(id: String, digest: String) {
        self.id = id
        self.digest = digest
    }

    public static func changed(_ id: String) -> ToolFailureError {
        ToolFailureError("This is no longer the request the alert showed, so nothing was decided. Read it, then decide.", effects: .none,
            owner: "approval " + id, code: "request_changed")
    }
}

private enum ShownRequestPart: TurnPart { static let unset: ShownRequest? = nil }

extension Turn {
    public var shownRequest: ShownRequest? {
        get { self[ShownRequestPart.self] }
        set { self[ShownRequestPart.self] = newValue }
    }
}
