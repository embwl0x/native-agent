import Foundation
import MindCore
import NativeAgentCore
import MacNerves
import DeskCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `NativeCognitionRuntime+TurnPresentation.swift` | Project cognition for a turn and bind its presentation |

extension NativeCognitionRuntime {
    private static let bodyLineRefreshInterval: TimeInterval = 20 * 60

    public nonisolated func attentionSignals(at date: Date) -> CognitiveAttentionSignals? {
        guard !Task.isCancelled else { return nil }
        return attentionProjection.read(at: date)
    }


    public func prepareTurnProjection(_ request: CognitiveCapsuleRequest, turn: Turn) async -> CognitionAtTurn {
        await bootstrap()
        let configuration = await substrate.configurationSnapshot()
        guard configuration.enabled, configuration.capsuleInjectionEnabled else {
            return .init(fixedAt: now(), capsule: nil, posture: nil)
        }
        var capsuleRequest = request
        let fixedAt: Date
        let posture: OrganismBehaviorPosture?
        if configuration.replyFeelings {
            let (bodySample, date, sample) = await organismBodySample()
            fixedAt = date
            let canonicalAffect = await substrate.canonicalAffectProjection(at: date)
            let organism = await organismKernel.refreshBodySchemaAndFrozenRead(
                bodySample, sample: sample, canonicalAffect: canonicalAffect, fixedAt: date)
            capsuleRequest = requestWithOrganismProjection(
                request, projection: organism.projection, toward: organism.toward, at: date)
            posture = organism.posture
        } else {
            fixedAt = now()
            posture = nil
        }
        if configuration.replyAssociations, let last = request.previousUserTurnAt {
            capsuleRequest.usualQuietSincePreviousUserTurn = usualQuiet(from: last, to: fixedAt)
        }
        let preparedCapsule = await substrate.prepareFrozenCapsulePresentation(
            capsuleRequest,
            at: fixedAt,
            turn: turn
        )
        return CognitionAtTurn(
            fixedAt: fixedAt,
            capsule: preparedCapsule?.nonEmptyCapsule,
            posture: posture,
            capsulePresentationCommit: preparedCapsule?.presentationCommit,
            why: preparedCapsule?.why
        )
    }

    public func commitTurnProjection(
        _ projection: CognitionAtTurn,
        request: CognitiveCapsuleRequest,
        turn: Turn
    ) async {
        guard request.resolvedTurnKind == .live else { return }
        await enterDoor()
        defer { leaveDoor() }
        if request.mode == .inject, let presentationCommit = projection.capsulePresentationCommit {
            guard await substrate.applyCapsulePresentationCommit(presentationCommit, turn: turn) else { return }
        }
        if let capsule = projection.capsule {
            lastInjectedCapsule = (capsule, request.userMessage)
            if request.mode == .inject,
               let line = Self.bodyLine(inCapsuleDynamicContext: capsule.dynamicContext) {
                lastInjectedBodyLine = line
                lastInjectedBodyLineAt = projection.fixedAt
            }
        }
        guard request.mode == .inject else { return }
        if projection.capsule != nil || projection.capsulePresentationCommit != nil {
            await substrate.flushCommittedCapsulePresentation(at: projection.fixedAt)
        }
    }

    public func commitReplyFeeling(_ projection: CognitionAtTurn, request: CognitiveCapsuleRequest) async {
        guard request.resolvedTurnKind == .live, request.mode == .inject,
              let commit = projection.capsulePresentationCommit else { return }
        await enterDoor()
        defer { leaveDoor() }
        await substrate.applyReplyFeelingCommit(commit)
    }

    func requestWithOrganismProjection(
        _ request: CognitiveCapsuleRequest,
        projection initialProjection: OrganismReadout,
        toward: OrganismTowardRead? = nil,
        at fixedAt: Date
    ) -> CognitiveCapsuleRequest {
        var projection = initialProjection
        var request = request
        request.toward = toward
        guard !projection.isNeutral else { return request }
        if request.mode == .inject,
           let line = projection.bodyLine,
           line == lastInjectedBodyLine,
           let last = lastInjectedBodyLineAt,
           fixedAt.timeIntervalSince(last) < Self.bodyLineRefreshInterval {
            projection.bodyLine = nil
        }
        var copy = request
        copy.organismProjection = projection
        return copy
    }

    public nonisolated static func bodyLine(inCapsuleDynamicContext dynamicContext: String) -> String? {
        dynamicContext
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.hasPrefix("- Body:") }
    }
}
