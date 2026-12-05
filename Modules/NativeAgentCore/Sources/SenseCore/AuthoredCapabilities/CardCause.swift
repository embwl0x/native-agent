import Synchronization
// Blueprint: | `CardCause.swift` | Reason a request drew an approval card |

public final class CardCause: Sendable {
    private let id: Mutex<String?>
    public init(_ id: String? = nil) { self.id = Mutex(id) }
    public var card: String? { id.withLock { $0 } }
    public func approved(by card: String) { id.withLock { $0 = card } }
}
