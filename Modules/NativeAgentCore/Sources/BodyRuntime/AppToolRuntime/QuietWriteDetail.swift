import PersistenceCore
// Blueprint: | `QuietWriteDetail.swift` | Owned readback detail after a Settings write |

/// Main-actor detail is taken exactly once per call so concurrent writes cannot borrow each other's evidence.
@MainActor
public final class QuietWriteDetail {
    private var pending: [String: JSONValue] = [:]

    public init() {}

    public func record(_ key: String, _ value: JSONValue) { pending[key] = value }

    public func take() -> [String: JSONValue] {
        defer { pending = [:] }
        return pending
    }
}
