import PersistenceCore
// Blueprint: | `QuietWriteDetail.swift` | Owned readback detail after a Settings write |

@MainActor
public final class QuietWriteDetail {
    public var phoneChange: (before: JSONValue, after: JSONValue)?
    private var pending: [String: JSONValue] = [:]

    public init() {}

    public func record(_ key: String, _ value: JSONValue) { pending[key] = value }

    public func take() -> [String: JSONValue] {
        defer { pending = [:] }
        return pending
    }
}
