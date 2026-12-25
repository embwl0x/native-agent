import Foundation
import PersistenceCore
import SenseCore
import UniformTypeIdentifiers
import os
// Blueprint: | `SlackWebAPI+NotificationDelivery.swift` | `SlackWebAPI.sendNotification`: a post and the file it carries go through the driver of a reply; checked preflight, API refusal and uncertain dispatch |

extension SlackWebAPI {
    private struct Sending: Sendable {
        var said = 0
        var file: CarriedFile?
    }

    public static func sendNotification(input: [String: JSONValue], carrying file: String?,
                                        dataRoot: URL) async -> AttentionDeliveryPorts.Sent {
        do { try requireConfiguredToken(dataRoot: dataRoot) }
        catch { return .init(.notDelivered(reason: error.localizedDescription)) }
        guard let channel = input["channel"]?.stringValue, !channel.isEmpty,
              let text = input["text"]?.stringValue, !text.isEmpty else {
            return .init(.notDelivered(reason: "Slack notification needs a channel and text"))
        }
        let reply = SlackPreparedReply.make(text: text, uploads: (file.map { [URL(fileURLWithPath: $0)] } ?? []).map {
            SlackPreparedUpload(path: $0.path, name: $0.lastPathComponent,
                mime: UTType(filenameExtension: $0.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
        })
        let sending = OSAllocatedUnfairLock(initialState: Sending())
        let driver = SlackReplyDriver(reply: reply, channel: channel, threadTs: input["thread_ts"]?.stringValue, dataRoot: dataRoot, settled: { step in
            sending.withLock {
                switch step {
                case .said: $0.said += 1
                case .file(let reply, _): $0.file = reply.uploads.first?.ending
                case .previewGone: break
                }
            }
        })
        let ending: NotificationDeliveryOutcome
        do {
            switch try await driver.deliver() {
            case .delivered, .fileUnconfirmed: ending = .delivered
            case .held: ending = .notDelivered(reason: "cancelled before it was sent")
            case .rejected(let reason): ending = .notDelivered(reason: reason)
            case .unknown(let reason), .truncated(let reason): ending = .unknown(sent: true, reason: reason)
            }
        } catch { ending = .notDelivered(reason: error.localizedDescription) }
        let sent = sending.withLock { $0 }
        return .after(sent.said, of: reply.textParts.count, ending: ending,
            file: file == nil ? nil : sent.file ?? CarriedFile(ending))
    }

    static func notificationFailure(_ error: Error) -> NotificationDeliveryOutcome {
        if let failure = error as? NotificationDeliveryFailure { return failure.outcome }
        if let url = error as? URLError,
           [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
            .internationalRoamingOff, .dataNotAllowed].contains(url.code) {
            return .notDelivered(reason: error.localizedDescription)
        }
        let ns = error as NSError
        if ns.domain == "NativeAgentSlack", [-400, -401].contains(ns.code) {
            return .notDelivered(reason: error.localizedDescription)
        }
        return .unknown(sent: true, reason: error.localizedDescription)
    }
}
