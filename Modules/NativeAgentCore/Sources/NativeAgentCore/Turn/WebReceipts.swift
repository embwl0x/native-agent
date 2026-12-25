import Synchronization
// Blueprint: | `WebReceipts.swift` | Byte counts and digests of the HTTP receipts issued in this turn |

final class WebReceipts: TurnPart, Sendable {
    static let unset: WebReceipts? = nil
    let stamps = Mutex<[String: (bytes: Int, digest: String)]>([:])
}

extension Turn {
    package func rememberWebReceipt(_ id: String, bytes: Int, digest: String) {
        self[WebReceipts.self]?.stamps.withLock { $0[id] = (bytes, digest) }
    }

    package func webReceipt(_ id: String) -> (bytes: Int, digest: String)? {
        self[WebReceipts.self]?.stamps.withLock { $0[id] }
    }
}
