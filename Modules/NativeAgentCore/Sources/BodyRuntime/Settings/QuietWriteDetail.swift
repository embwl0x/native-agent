import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `QuietWriteDetail.swift` | Owned readback detail after a Settings write |

@MainActor
public final class QuietWriteDetail {
    public var readback: (before: JSONValue, after: JSONValue)?
    var restoring: [String: JSONValue]?
    var expectedAccess: String?
    var expecting: [String: JSONValue]?
    private(set) var saved: [String: JSONValue] = [:]
    private(set) var changed: Bool?

    func record(_ write: TrustCenter.PolicyWrite, reversible: Bool, access: (before: String, after: String)? = nil, value: (TrustPolicy) -> JSONValue) {
        readback = (value(write.previous), value(write.policy))
        changed = write.before != write.after
        saved = ["saved_before": .object(write.before), "saved_after": .object(write.after)]
        if let access {
            saved["chat_access_before"] = .string(access.before)
            saved["chat_access_after"] = .string(access.after)
            if access.before != access.after { changed = true }
        }
        if changed == true && !reversible {
            record("undo_unavailable", .string("That setting cannot restore the exact saved policy."))
        }
    }

    private var pending: [String: JSONValue] = [:]

    public init() {}

    public func record(_ key: String, _ value: JSONValue) { pending[key] = value }

    public func take() -> [String: JSONValue] {
        defer { pending = [:] }
        return pending
    }
}
