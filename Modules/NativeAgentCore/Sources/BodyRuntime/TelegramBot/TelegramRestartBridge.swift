import Foundation
import PersistenceCore
// Blueprint: | `TelegramRestartBridge.swift` | Authorized Telegram restart and deferred termination after reply attempt. |

public struct TelegramRestartBridge: Sendable {
    public typealias DeferredRestart = @Sendable (
        _ reason: String
    ) async -> (envelope: JSONValue, armTerminate: (@Sendable () -> Void)?)

    let dataRoot: URL
    private let deferredRestart: DeferredRestart

    public init(dataRoot: URL, deferredRestart: @escaping DeferredRestart) {
        self.dataRoot = dataRoot
        self.deferredRestart = deferredRestart
    }

    public func ownerUserId() throws -> Int64? {
        try TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot, resolveCredential: false)?.ownerUserId
    }

    public func requestRestart(reason: String) async -> TelegramSlashDispatchOutcome {
        let (envelope, armTerminate) = await deferredRestart(reason)
        guard case .object(let obj) = envelope else {
            return TelegramSlashDispatchOutcome(
                reply: "Restart failed: unexpected coordinator response."
            )
        }
        if obj["world"]?.stringValue == "settling" {
            guard let armTerminate, let receipt = obj["dispatch_receipt_id"]?.stringValue else {
                return TelegramSlashDispatchOutcome(reply: "Restart handoff was incomplete.")
            }
            return TelegramSlashDispatchOutcome(
                reply: "NativeAgent restart is pending. The replacement launch settles receipt \(receipt).",
                afterReplySent: armTerminate)
        }
        if obj["reason"]?.stringValue == "cooldown" {
            let retry: String = {
                if case .double(let n)? = obj["retryAfterSeconds"],
                   let seconds = Int(exactly: n.rounded(.towardZero)) { return String(seconds) }
                return "?"
            }()
            return TelegramSlashDispatchOutcome(
                reply: "Restart refused: a tool-initiated restart fired within the last 10 minutes. Retry in \(retry)s."
            )
        }
        return TelegramSlashDispatchOutcome(
            reply: "Restart failed: \(obj["reason"]?.stringValue ?? "unknown"). \(obj["detail"]?.stringValue ?? "")"
        )
    }
}
