import Synchronization
import Foundation
import NativeAgentCore
import os
import DeskCore
import SenseCore
// Blueprint: | `iCloudBridge+SessionDelivery.swift` | Bound device route owns its run's phone movement; conflated progress joins before terminal recovery or a wordless ending. |

extension iCloudBridge {
    public func sessionDelivery(_ context: SessionTurnDelivery.Context) throws -> SessionTurnDelivery.Recipient? {
        guard context.dataRoot.standardizedFileURL == sync.dataRoot.standardizedFileURL,
              let route = context.route, ConversationSurfaceProfile(route.surface).isIOSRemote else { return nil }
        guard let sourceKey = route.sourceKey, AgentBridgeCompletionRoute.isValidIOSDeviceRouteKey(sourceKey) else {
            throw ToolFailureError("The phone reply route names no device; nothing was sent.", argumentPath: "route.sourceKey",
                accepted: "iphone, iphone:<device name>", effects: .none)
        }
        guard let replyTo = route.replyTo else {
            throw ToolFailureError("The phone reply route names no client surface; nothing was sent.", argumentPath: "route.replyTo",
                accepted: ICloudPhoneRoute.clientSurfaces.sorted().joined(separator: ", "), effects: .none)
        }
        let dataRoot = sync.dataRoot
        let liveTurns = sync.liveTurns
        let sender = ICloudConflatedSender()
        let text = Mutex(ICloudTextDeltaCoalescer())
        let presence = Mutex(PhoneTurnPresence())
        let moved = Mutex(false)
        let target = ["transport": "icloud", "source": "mac", "replyTo": replyTo, "targetSourceKey": sourceKey]
        liveTurns.own(sessionId: context.sessionID, runId: context.runID)
        return .init(progress: { event in
            if let line = presence.withLock({ $0.line(after: event) }) {
                moved.withLock { $0 = true }
                sender.submit(key: "movement") {
                    do {
                        _ = try await self.sendChatMessage(text: line, sessionID: context.sessionID,
                            correlationID: context.runID, metadata: target.merging(["kind": "writing", "live": "true"]) { $1 },
                            messageID: "live-\(context.runID)-writing-" + UUID().uuidString)
                    } catch { nativeLog("Phone session presence unavailable: %@", error.localizedDescription) }
                }
            }
            guard case .delta(let delta) = event, !delta.isEmpty,
                  let flush = text.withLock({ $0.push(delta: delta) }) else { return }
            moved.withLock { $0 = true }
            sender.submit(key: "movement") {
                do {
                    _ = try await self.sendChatMessage(text: flush.text, sessionID: context.sessionID,
                        correlationID: context.runID, metadata: target.merging(["kind": "text_delta", "live": "true",
                            "seq": String(flush.sequence)]) { $1 })
                } catch { nativeLog("Phone session preview unavailable: %@", error.localizedDescription) }
            }
        }, finish: { failure in
            await sender.finish()
            defer { liveTurns.release(sessionId: context.sessionID, runId: context.runID) }
            do {
                if let response = try await TurnRunner.savedReply(dataRoot: dataRoot,
                    sessionId: context.sessionID, runId: context.runID) {
                    _ = try await self.recoverReply(response, route: AgentBridgeCompletionRoute(surface: "ios",
                        sessionId: context.sessionID, sourceKey: sourceKey, replyTo: replyTo,
                        correlationId: context.runID), liveTurn: true)
                    return
                }
                guard moved.withLock({ $0 }) else { return }
                let stopped = try failure is CancellationError
                    || ChatCancelFlag.isStopped(dataRoot: dataRoot, sessionId: context.sessionID, runId: context.runID)
                var ending = target.merging(["live": "true", "kind": failure == nil ? "final" : stopped ? "cancelled" : "error"]) { $1 }
                if let failure, !stopped {
                    ending["errorDetail"] = iCloudBridge.phoneErrorDetail(failure.localizedDescription)
                }
                _ = try await self.sendChatMessage(text: "", sessionID: context.sessionID, correlationID: context.runID,
                    metadata: ending, messageID: "live-\(context.runID)-terminal")
            } catch { nativeLog("Phone session reply remains unconfirmed: %@", error.localizedDescription) }
        })
    }
}
