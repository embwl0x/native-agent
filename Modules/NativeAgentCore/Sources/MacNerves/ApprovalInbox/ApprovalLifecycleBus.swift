import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ApprovalLifecycleBus.swift` | `ApprovalLifecycleBus`: post-commit fan-out, and which held host call still waits on an approval; no decision authority. |

public enum ApprovalLifecyclePhase: String, Sendable, Equatable {
    case requested
    case resolved
    case executed
}

public struct ApprovalLifecycleEvent: Sendable, Equatable {
    public let phase: ApprovalLifecyclePhase
    public let record: ApprovalRecord
    public let result: JSONValue?

    public init(phase: ApprovalLifecyclePhase, record: ApprovalRecord, result: JSONValue? = nil) {
        self.phase = phase
        self.record = record
        self.result = result
    }
}

public actor ApprovalLifecycleBus {
    public static let shared = ApprovalLifecycleBus()

    public struct HostContext: Sendable {
        public let turn: Turn
        public let effectOptions: AuthoredEffectOptions
        public let effectExecutor: AuthoredEffectExecutor?
        public init(turn: Turn, effectOptions: AuthoredEffectOptions, effectExecutor: AuthoredEffectExecutor?) {
            self.turn = turn
            self.effectOptions = effectOptions
            self.effectExecutor = effectExecutor
        }
    }
    private var continuations: [UUID: (host: Bool, reply: AsyncStream<ApprovalLifecycleEvent>.Continuation, context: HostContext?)] = [:]
    private var filedCards: [UUID: Set<String>] = [:]

    public func events(forHostCall hostID: UUID? = nil, context: HostContext? = nil) -> AsyncStream<ApprovalLifecycleEvent> {
        let id = hostID ?? UUID()
        if hostID != nil { filedCards[id] = [] }
        let pair = AsyncStream<ApprovalLifecycleEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )
        continuations[id] = (hostID != nil, pair.continuation, context)
        pair.continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return pair.stream
    }

    public func publish(_ event: ApprovalLifecycleEvent) {
        if event.phase == .requested, let id = hostCallID(event.record) {
            filedCards[id]?.insert(event.record.id)
        }
        if event.phase == .resolved || event.phase == .executed {
            if event.record.state.isTerminal,
               let id = hostCallID(event.record) { continuations[id]?.reply.yield(event) }
        }
        for continuation in continuations.values where !continuation.host {
            continuation.reply.yield(event)
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)?.reply.finish()
    }

    public func finish(_ id: UUID) -> Set<String> {
        removeContinuation(id)
        return filedCards.removeValue(forKey: id) ?? []
    }

    public func isHeld(_ record: ApprovalRecord) -> Bool {
        hostCallID(record).flatMap { continuations[$0]?.host } == true
    }

    public func awaitsHostReply(_ record: ApprovalRecord) -> Bool {
        record.status == "resolved" && isHeld(record)
    }

    public func hostContext(_ record: ApprovalRecord) -> HostContext? {
        hostCallID(record).flatMap { continuations[$0]?.context }
    }

    private func hostCallID(_ record: ApprovalRecord) -> UUID? {
        guard case .object(let fields) = record.payload, case .string(let raw)? = fields["hostCallID"] else { return nil }
        return UUID(uuidString: raw)
    }
}
