import Foundation
import PersistenceCore
import SenseCore
import os
// Blueprint: | `TelegramNotificationDelivery.swift` | `TelegramPollLoop.sendNotification`: a post and the file it carries go through the driver of a reply; words are accepted only when all of them arrived, partly accepted words stay unknown, and whatever became of the file, its words stay accepted |

extension TelegramPollLoop {
    private struct Sending: Sendable {
        var state: TelegramAssistantDeliveryState?
        var failure: String?
    }

    public static func sendNotification(_ token: String, _ destination: TelegramDestination, _ text: String,
                                        carrying file: String?) async -> AttentionDeliveryPorts.Sent {
        guard !token.isEmpty, !text.isEmpty else {
            return .init(.notDelivered(reason: "Telegram notification needs credentials and a nonempty message"))
        }
        let words = TelegramAssistantDeliveryState(answer: text, files: []).packets().joined().count
        let sending = OSAllocatedUnfairLock(initialState: Sending())
        let driver = TelegramAssistantDeliveryDriver(
            token: token, destination: destination, draftKey: "", turn: nil, silent: false,
            recordFailure: { failure in sending.withLock { $0.failure = failure } },
            persistDelivery: { state in sending.withLock { $0.state = state } },
            holdDelivery: { Task.isCancelled },
            sendFile: { path, bytes in try await sendFile(token: token, destination: destination, path: path, data: bytes) })
        let outcome = await driver.finalize(reply: text, files: file.map { [TelegramReplyFile(path: $0, wordsBefore: nil)] } ?? [])
        let sent = sending.withLock { $0 }
        let ending: NotificationDeliveryOutcome = switch outcome {
        case .delivered: .delivered
        case .held: .notDelivered(reason: "cancelled before it was sent")
        case .failed(let reason): .notDelivered(reason: sent.failure ?? reason)
        case .outcomeUnknown(let reason): .unknown(sent: true, reason: sent.failure ?? reason)
        }
        return .after(sent.state?.confirmedMessageIds.count ?? 0, of: words, ending: ending,
            file: file == nil ? nil : sent.state?.ending(0) ?? CarriedFile(ending))
    }
}
