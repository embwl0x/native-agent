import Foundation
import SenseCore
import DeskCore
import NativeAgentCore
import PersistenceCore
import MindCore
import NativeAgentShared
// Blueprint: | `TurnRunner+CognitiveProjection.swift` | Prepare, deliver and commit the turn's cognitive projection |

extension TurnRunner {
    func prepareCognitiveTurnProjection(
        surface: String,
        userMessage: String,
        sessionId: String,
        fromUser: Bool,
        reminders: @escaping CognitiveReminderRead.Reader,
        turn: Turn
    ) async throws -> (request: CognitiveCapsuleRequest, projection: CognitionAtTurn)? {
        guard let cognitiveRuntime else { return nil }
        let speaker: String?
        if let author = turn.afterTurnOrigin?.attribution ?? turn.messageAttribution {
            speaker = author.speaker == .unknown ? nil : CognitiveCareProvenance.personKey(author.speakerKey)
        } else {
            speaker = fromUser ? CognitiveCare.ownerKey : Self.cognitivePeerSpeaker(sessionId: sessionId, dataRoot: dataRoot, turn: turn)
        }
        let request = CognitiveCapsuleRequest(
            surface: surface,
            userMessage: turn.queryUserMessage ?? userMessage,
            sessionId: sessionId,
            mode: .inject,
            maximumCharacters: try ContextBudgetPolicy.resolve(turn: turn).capsuleChars,
            turnKind: Self.cognitiveMessageTurnKind(),
            fromUser: fromUser,
            previousUserTurnAt: fromUser ? UserTurnStamp.visit(turn)?.previous : nil,
            speaker: speaker
        )
        var projectionTurn = turn
        projectionTurn[CognitiveReminderRead.self] = reminders
        return (request, await cognitiveRuntime.prepareTurnProjection(request, turn: projectionTurn))
    }

    static func contextByAppendingCognitiveCapsule(
        to context: TurnContext,
        projection: CognitionAtTurn?
    ) async -> TurnContext {
        guard let runtimeContext = Self.cognitiveRuntimeContext(
            capsule: projection?.capsule,
            posture: projection?.posture
        ) else {
            return context
        }
        var projectedContext = context
        projectedContext.innerStream.append(runtimeContext)
        projectedContext.cognitiveRuntimeContext = runtimeContext
        projectedContext.cognitiveFeelingFrame = projection?.capsule?.feelingFrame
        projectedContext.cognitiveReminder = projection?.capsulePresentationCommit?.reminder
        return projectedContext
    }

    func commitDeliveredCognitiveTurnProjection(
        _ prepared: (request: CognitiveCapsuleRequest, projection: CognitionAtTurn)?,
        turn: Turn
    ) async {
        guard let prepared, let cognitiveRuntime else { return }
        let (request, projection) = prepared
        if let why = projection.why {
            TurnTraceBus.fire(TurnTraceEvent(
                turnId: turn.id, kind: "mind.why", sessionId: request.sessionId,
                surface: request.surface, payload: why,
                turn: turn
            ), on: turnTraceBus)
        }
        await cognitiveRuntime.commitTurnProjection(
            projection,
            request: request,
            turn: turn
        )
    }

    static let cognitiveHeaderLine = "[CognitiveSubstrate] private — it colors you; never quote it."

    func commitRepliedCognitiveTurnProjection(
        _ prepared: (request: CognitiveCapsuleRequest, projection: CognitionAtTurn)?
    ) async {
        guard let prepared, let cognitiveRuntime else { return }
        await cognitiveRuntime.commitReplyFeeling(prepared.projection, request: prepared.request)
    }

    static func cognitiveRuntimeContext(
        capsule: CognitiveCapsule?,
        posture: OrganismBehaviorPosture?
    ) -> String? {
        var sections: [String] = []
        if let posture {
            sections.append(posture.privateRuntimeContext())
        }
        if let capsule,
           !capsule.combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append(Self.cognitiveHeaderLine + "\n" + capsule.combined)
        }
        let combined = sections
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        return combined.isEmpty ? nil : combined
    }
}
