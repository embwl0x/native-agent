import MindCore
import Foundation
import NativeAgentShared
import SenseCore
import PersistenceCore
import MacNerves
// Blueprint: | `TurnEngineResult.swift` | Completed output, dispatch evidence and counters |


public struct TurnEngineResult: Sendable {
    public typealias TerminalState = TurnTraceEvent.TerminalState

    public enum TerminalReason: String, Sendable {
        case replyCompleted = "reply_completed"
        case approvalRequired = "approval_required"
        case interactionRequired = "interaction_required"
        case providerRequired = "provider_required"
        case cancelled
        case providerInterrupted = "provider_interrupted"
        case providerFailed = "provider_failed"
        case executionFailed = "execution_failed"
        case incomplete
        case completionUnreported = "completion_unreported"

        public var state: TerminalState {
            switch self {
            case .replyCompleted: return .completed
            case .approvalRequired, .interactionRequired, .providerRequired: return .waiting
            case .cancelled: return .stopped
            case .providerInterrupted, .incomplete, .completionUnreported: return .interrupted
            case .providerFailed, .executionFailed: return .failed
            }
        }
    }

    public struct LoopCounters: Sendable {
        public internal(set) var providerAttemptCount = 0
        public internal(set) var failedProviderAttemptCount = 0
        /// First issued attempt of each loop iteration; retries are separate.
        public internal(set) var providerRoundCount = 0
        public internal(set) var toolRoundCount = 0
        public internal(set) var roundsAfterToolFailureCount = 0
        public internal(set) var protocolViolationRoundCount = 0
        var protocolViolationStreak = 0
        public internal(set) var emptyReplyRoundCount = 0
    }

    public enum CompletionState: Sendable, Equatable {
        case completed
        case incomplete
    }
    public struct TerminalObservation: Sendable, Equatable {
        public let reasoningEffort: String
        public let toolSchemaCount: Int
        public let contextSource: String
        public let contextSelectedAtomCount: Int
        public let contextPacketCharacters: Int
        public let contextExpandablePointerCount: Int
        public var contextAssociationWalkMicroseconds: Int? = nil

        public init(
            reasoningEffort: String,
            toolSchemaCount: Int,
            contextSource: String,
            contextSelectedAtomCount: Int,
            contextPacketCharacters: Int,
            contextExpandablePointerCount: Int
        ) {
            self.reasoningEffort = reasoningEffort
            self.toolSchemaCount = max(0, toolSchemaCount)
            self.contextSource = contextSource
            self.contextSelectedAtomCount = max(0, contextSelectedAtomCount)
            self.contextPacketCharacters = max(0, contextPacketCharacters)
            self.contextExpandablePointerCount = max(0, contextExpandablePointerCount)
        }

        init(context: TurnContext) {
            self.init(
                reasoningEffort: context.reasoningEffort,
                toolSchemaCount: context.toolSchemas.count,
                contextSource: context.fluidContextTurn == nil ? "direct" : "fluid_context",
                contextSelectedAtomCount: context.fluidContextTurn?.packet.selectedItems.count ?? 0,
                contextPacketCharacters: context.fluidContextTurn?.packet.characterCount ?? 0,
                contextExpandablePointerCount: context.fluidContextTurn?.packet.expandablePointers.count ?? 0
            )
            contextAssociationWalkMicroseconds = context.fluidContextTurn?.packet.associationWalkMicroseconds
        }
    }

    public typealias ToolDispatchRecord = MindCore.ToolDispatchRecord

    public let reply: String
    public let modelUsed: String
    public let recalledIds: [String]
    public let toolDispatches: [ToolDispatchRecord]
    public let elapsedMs: Int
    /// Only owners with authoritative provider completion counts may supply accounting; unknown stays nil.
    public let providerCallCount: Int?
    /// Terminal truth comes from the engine's evidence, never from nonempty reply prose.
    public let completionState: CompletionState?
    public let terminalReason: TerminalReason?
    public let loopCounters: LoopCounters?
    public let cognitiveContextDelivered: Bool
    public internal(set) var afterReply: AfterReply?
    var quietReflection: String?
    /// Retain working commentary on user-facing surfaces; only explicit answer-only callers trim at this recorded boundary.
    public let workingCommentaryCharacters: Int?

    public init(
        reply: String,
        modelUsed: String,
        recalledIds: [String],
        toolDispatches: [ToolDispatchRecord],
        elapsedMs: Int,
        providerCallCount: Int? = nil,
        completionState: CompletionState? = nil,
        afterReply: AfterReply? = nil,
        workingCommentaryCharacters: Int? = nil,
        terminalReason: TerminalReason? = nil,
        loopCounters: LoopCounters? = nil,
        cognitiveContextDelivered: Bool = false
    ) {
        self.reply = ChatRichContentParser.visibleText(reply)
        self.modelUsed = modelUsed
        self.recalledIds = recalledIds
        self.toolDispatches = toolDispatches
        self.elapsedMs = elapsedMs
        self.providerCallCount = providerCallCount
        self.completionState = completionState
        self.terminalReason = terminalReason
        self.loopCounters = loopCounters
        self.cognitiveContextDelivered = cognitiveContextDelivered
        self.afterReply = afterReply
        self.workingCommentaryCharacters = workingCommentaryCharacters
    }

    func resolvedTerminalReason(dataRoot: URL?) -> TerminalReason {
        if let terminalReason { return terminalReason }
        let approvalDispatches = toolDispatches.filter { ChatToolOutcome.isWaitingApproval($0.result) }
        if !approvalDispatches.isEmpty {
            // Receipts record filing, not whether the approval is still outstanding.
            let approvalIDs = approvalDispatches.compactMap { dispatch -> String? in
                guard case .object(let object) = dispatch.result,
                      case .string(let rawID)? = object["approvalId"] ?? object["approval_id"] else { return nil }
                let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                return id.isEmpty ? nil : id
            }
            guard approvalIDs.count == approvalDispatches.count, let dataRoot,
                  let rows = try? SwiftNativeApprovalInbox(root: dataRoot).pendingUnlocked() else { return .completionUnreported }
            let pendingIDs = Set(rows.map(\.id))
            if approvalIDs.contains(where: pendingIDs.contains) { return .approvalRequired }
        }
        if toolDispatches.contains(where: {
            let reply = ToolResult($0.result)
            return reply.isWaitingInteraction
        }) { return .interactionRequired }
        switch completionState {
        case .completed: return .replyCompleted
        case .incomplete: return .incomplete
        case nil: return .completionUnreported
        }
    }

    func observingTerminal(reason: TerminalReason, counters: LoopCounters, cognitiveContextDelivered: Bool) -> Self {
        Self(
            reply: reply, modelUsed: modelUsed, recalledIds: recalledIds,
            toolDispatches: toolDispatches, elapsedMs: elapsedMs,
            providerCallCount: providerCallCount,
            completionState: completionState, afterReply: afterReply,
            workingCommentaryCharacters: workingCommentaryCharacters,
            terminalReason: reason, loopCounters: counters, cognitiveContextDelivered: cognitiveContextDelivered
        )
    }
}
