import Foundation
import SenseCore
// Blueprint: | `TelegramLongPollSession.swift` | Per-session offset and health checkpoint state for Telegram long polling. |

public actor TelegramLongPollSession {
    struct SuccessfulPoll: BodySignal {}
    let current = URLSession(configuration: .ephemeral)
    public private(set) var lastSuccessfulPollAt: Date?
    private var lastHealthCheckpointAt: Date?

    public init() {}

    func recordSuccessfulPoll() -> Bool {
        let now = Date()
        lastSuccessfulPollAt = now
        NotificationCenter.default.post(SuccessfulPoll())
        if let lastHealthCheckpointAt,
           now.timeIntervalSince(lastHealthCheckpointAt) < SwiftNativeLoopScheduler.healthCheckpointInterval { return false }
        lastHealthCheckpointAt = now
        return true
    }

}
