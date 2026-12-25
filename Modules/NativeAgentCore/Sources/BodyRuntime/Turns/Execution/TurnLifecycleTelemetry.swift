import Dispatch
import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `TurnLifecycleTelemetry.swift` | Emit payload-free lifecycle milestones, each with its time since the turn arrived: first model text, first words the user can read and last word are three |

public enum TurnLifecycleMilestone: String, CaseIterable, Sendable {
    case turnAccepted = "turn.accepted"
    case contextReady = "context.ready"
    case providerRequestStarted = "provider.requestStarted"
    case providerFirstDelta = "provider.firstDelta"
    case surfaceOutputEnqueued = "surface.outputEnqueued"
    case surfaceFirstRender = "surface.firstRender"
    case surfaceLastWord = "surface.lastWord"
}

public enum TurnLifecycleTelemetry {
    public static func emit(
        _ milestone: TurnLifecycleMilestone,
        surface: String,
        sessionId: String? = nil,
        observedBy: String,
        since startNs: UInt64? = nil,
        counts: [String: Int64] = [:],
        flags: [String: Bool] = [:],
        at: Date = Date(),
        turnId: String? = TurnTraceContext.turnId,
        on bus: TurnTraceBus? = nil,
        turn: Turn?
    ) {
        guard let turnId else { return }
        var payload: [String: JSONValue] = [
            "schema": .string("turn.lifecycle.v1"),
            "milestone": .string(milestone.rawValue),
            "observedBy": .string(observedBy),
        ]
        if let startNs {
            payload["elapsedMs"] = .int(elapsedMs(since: startNs))
        }
        if let turn { payload["sinceArrivalMs"] = .int(Int64(max(0, at.timeIntervalSince(turn.startedAt)) * 1_000)) }
        if !counts.isEmpty {
            payload["counts"] = .object(counts.mapValues { .int(max(0, $0)) })
        }
        if !flags.isEmpty {
            payload["flags"] = .object(flags.mapValues(JSONValue.bool))
        }
        TurnTraceBus.fire(TurnTraceEvent(
            turnId: turnId,
            ts: at,
            kind: milestone.rawValue,
            sessionId: sessionId,
            surface: surface,
            payload: .object(payload),
            turn: turn
        ), on: bus ?? TurnTraceContext.bus ?? .shared)
    }

    private static func elapsedMs(since startNs: UInt64) -> Int64 {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        guard nowNs >= startNs else { return 0 }
        return Int64((nowNs - startNs) / 1_000_000)
    }
}
