import Foundation
// Blueprint: | `PartError.swift` | Part failures and staging evidence |

public enum PartError: Error, LocalizedError {
    case invalid(String)
    case notFound(String)
    /// The version was staged by this call (committed: the write returned; else the write was attempted and may be on disk) and the call did not complete.
    case stagedButFailed(digest: String, committed: Bool, why: String)

    static func saveRefusal(_ why: String) -> PartError {
        .invalid(why + " Nothing was saved.")
    }

    public var errorDescription: String? {
        switch self {
        case .invalid(let why): return why
        case .notFound(
            let name): return "No ability has id or name \(name). Use app {action:\"ability.list\"} to choose an exact id, or ability.save to create one."
        case .stagedButFailed(_, let committed, let why): return "\(committed ? "staged" : "staging attempted"), the call did not complete: \(why)"
        }
    }
}
