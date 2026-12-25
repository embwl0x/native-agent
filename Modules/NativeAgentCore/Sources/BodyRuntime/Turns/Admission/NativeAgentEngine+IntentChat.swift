import MindCore
import NativeAgentCore
import Foundation
import NativeAgentShared
import MacNerves
import ProviderRouting
import SenseCore

// Blueprint: | `NativeAgentEngine+IntentChat.swift` | `NativeAgentEngine.replyToIntent`; Capture location before queue admission; files come already read by the tray's rules |

extension NativeAgentEngine {
    public func replyToIntent(_ message: String, attachments: [MultimodalAttachment] = []) async throws -> String {
        let snapshot = try await providers.routing.checkedProviderSnapshot()
        guard let selection = snapshot.routing.preferences["chat"] else {
            throw ProviderRoutingError.underlying("canonical routing snapshot is incomplete")
        }
        let anchor = try ConversationAnchor.checkedCurrent(dataRoot: dataRoot)
        let sessionID = try TurnRunner.resolveSessionId(anchor?.sessionId ?? UUID().uuidString)
        do {
            let outcome = try await ConversationAnchor.publish(
                sessionId: sessionID, source: "siri", conversationKind: .direct, dataRoot: dataRoot
            )
            if case .refused(let reason) = outcome {
                nativeLog("Siri conversation anchor publication refused: %@", reason.rawValue)
            }
        } catch let error as ConversationAnchor.ReadFailure {
            throw error
        } catch {
            nativeLog("Siri conversation anchor publication failed: %@", error.localizedDescription)
        }
        let takeover = await MacWorkContinuation.admit(message)
        var turn = Turn(dataRoot: dataRoot, session: sessionID)
        turn.envelope = .native("intent:chat")
        turn.macContinuation = takeover
        turn.messageAttribution = MessageAttribution(.owner, relay: .init(surface: "siri"))
        let request = TurnRequest(
            message: message, sessionID: sessionID, model: selection.model, reasoningEffort: selection.reasoningEffort,
            fileAccess: "auto", attachments: attachments, persona: nil, surface: "chat", suppressUserAppend: false,
            attribution: turn.messageAttribution, replacementAssistantMessageID: nil, serviceTier: selection.serviceTier, threadKind: .direct)
        let admitted = try await TurnAdmission.withStopRegistration(turn: turn, sessionID: sessionID) { held in
            try await TurnAdmission.shared.run(dataRoot: dataRoot, sessionID: sessionID,
                arrival: request.arrival(.shown), turn: held) { held in
                let routed = request.turn(dataRoot: held.dataRoot, id: held.id, parent: held)
                return try await request.chat(on: self.chatClient(profile: .mac), holding: routed)
            }
        }
        switch admitted {
        case .ran(let reply): return reply.output
        case .steered: return "\(AgentVoice.live.Subject) \(AgentVoice.live.verb("be")) taking that into the work in progress now."
        }
    }
}
