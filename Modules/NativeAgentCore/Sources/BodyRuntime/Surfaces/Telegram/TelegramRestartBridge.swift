import Foundation
import PersistenceCore
// Blueprint: | `TelegramRestartBridge.swift` | Authorized Telegram restart and deferred termination after reply attempt. |

public struct TelegramRestartBridge: Sendable {
    public typealias DeferredRestart = @Sendable (
        _ reason: String
    ) async -> AppRelaunch.RestartOutcome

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
        switch await deferredRestart(reason) {
        case .pending(let receipt, _, let armTerminate):
            return TelegramSlashDispatchOutcome(
                reply: "NativeAgent restart is pending. The replacement launch settles receipt \(receipt).",
                afterReplySent: armTerminate)
        case .cooldown(let duration, let retryAfterSeconds, _, _):
            let retry = unsafe String(format: "%.0f", retryAfterSeconds)
            let window = duration.truncatingRemainder(dividingBy: 60) == 0
                ? "\(Int(duration / 60)) minutes" : "\(Int(duration)) seconds"
            return TelegramSlashDispatchOutcome(
                reply: "Restart refused: a tool-initiated restart fired within the last \(window). Retry in \(retry)s."
            )
        case .failed(let reason, let detail, _), .stopped(let reason, let detail, _):
            return TelegramSlashDispatchOutcome(
                reply: "Restart failed: \(reason). \(detail)"
            )
        }
    }
}
