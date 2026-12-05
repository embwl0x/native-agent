import Synchronization
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ContextPreparedTurn.swift` | Prepared context lease, packet, feedback and expansion budget |

/// Only mandatory overflow permits expansion; record actual reserved room because the ceiling may grant less than requested.
public struct ContextFlowBudgetExpansion: Sendable, Equatable {
    public let requestedCharacterBudget: Int
    public let effectiveCharacterBudget: Int
    public let maximumCharacterBudget: Int
    public let mandatoryCharacterBudget: Int
    public let grantedPostMandatoryReserve: Int
}

/// Owns the immutable generation lease for the complete provider/tool loop. Copying this reference into derived TurnContext values preserves the pin.
public final class ContextPreparedTurn: Sendable {
    public let mode: ContextFlowMode
    public let kernel: StablePromptKernel
    public let mirror: RequiredDocumentMirror
    public let packet: ContextPacket
    public let lease: ContextGenerationLease
    public let generation: ContextStoredGeneration
    public let need: NeedSignal
    public let turnTime: Date
    public let budgetExpansion: ContextFlowBudgetExpansion?
    private let feedbackHandler: (@Sendable (
        ContextFeedbackSignal,
        [ContextAtomID],
        [String]
    ) async -> Void)?
    private struct Feedback {
        var deliveryRecorded = false
        var associationPages: [String: (id: ContextAtomID, text: String)] = [:]
        var deliveredSelections: Set<ContextAtomID> = []
        var memoryRecordProvenance: [String]?
        var atomMemoryRecords: [ContextAtomID: String] = [:]
        var listedMemoryRecords: [ContextAtomID: String] = [:]
        var correctedRecordIDs: Set<String> = []
    }
    private let feedback = Mutex(Feedback())
    private let deliveryHandler: (@Sendable ([ContextPacketItem]) async -> Void)?
    private let verifier: (@Sendable ([ContextStoredAtom]) async -> ContextTurnExclusion)?

    public init(
        mode: ContextFlowMode,
        kernel: StablePromptKernel,
        mirror: RequiredDocumentMirror,
        packet: ContextPacket,
        lease: ContextGenerationLease,
        generation: ContextStoredGeneration,
        need: NeedSignal,
        turnTime: Date,
        budgetExpansion: ContextFlowBudgetExpansion? = nil,
        deliveryHandler: (@Sendable ([ContextPacketItem]) async -> Void)? = nil,
        feedbackHandler: (@Sendable (
            ContextFeedbackSignal,
            [ContextAtomID],
            [String]
        ) async -> Void)? = nil,
        verifier: (@Sendable ([ContextStoredAtom]) async -> ContextTurnExclusion)? = nil
    ) {
        self.verifier = verifier
        self.mode = mode
        self.kernel = kernel
        self.mirror = mirror
        self.packet = packet
        self.lease = lease
        self.generation = generation
        self.need = need
        self.turnTime = turnTime
        self.budgetExpansion = budgetExpansion
        self.feedbackHandler = feedbackHandler
        self.deliveryHandler = deliveryHandler
    }

    /// Expansion re-checks the one atom it opens, as the choice did: an atom its owner retired or narrowed since the turn began is not opened.
    public func verify(_ pointer: ContextAtomPointer) async -> ContextTurnExclusion {
        guard let verifier else { return ContextTurnExclusion() }
        return await verifier(generation.atoms(id: pointer.atomID))
    }

    /// Resolve record IDs through the projection owner in the leased generation; attach once before sharing and keep packets, fingerprints and receipts
    /// identity-free.
    public var selectedMemoryRecordIDs: [String] {
        feedback.withLock { $0.memoryRecordProvenance ?? [] }
    }

    /// Scored records explain selection receipts, never memory use.
    public func memoryRecordID(for atomID: ContextAtomID) -> String? {
        feedback.withLock { $0.listedMemoryRecords[atomID] }
    }

    public func attachMemoryRecordProvenance(
        _ recordIDs: [String], atomRecords: [ContextAtomID: String] = [:]
    ) {
        let bounded = Array(Set(recordIDs.filter { !$0.isEmpty })).sorted().prefix(32)
        feedback.withLock { state in
            guard state.memoryRecordProvenance == nil else { return }
            state.memoryRecordProvenance = Array(bounded)
            let selected = Set(packet.receipt.selectedAtomIDs)
            let acceptedRecords = Set(bounded)
            state.atomMemoryRecords = atomRecords.filter {
                selected.contains($0.key) && acceptedRecords.contains($0.value)
            }
            state.listedMemoryRecords = atomRecords
        }
    }

    /// Signal only after canonical confirmation, with exact selected-record attribution; completion, unrelated memories and duplicate retries grant no credit.
    @concurrent public func recordAppliedMemoryCorrection(recordID: String, replacementID: String) async {
        guard !replacementID.isEmpty, replacementID != recordID else { return }
        let atoms: [ContextAtomID] = feedback.withLock { state in
            let matched = state.atomMemoryRecords.filter { $0.value == recordID }.map(\.key).sorted()
            guard !matched.isEmpty, state.correctedRecordIDs.insert(recordID).inserted else { return [] }
            return matched
        }
        guard !atoms.isEmpty else { return }
        await feedbackHandler?(.correction(.contradicts), atoms, ["memory-correction:\(replacementID)"])
    }

    package func openedAssociation(_ page: ContextExpansionResult) {
        guard !page.text.isEmpty, packet.associationPointers.contains(page.pointer) else { return }
        feedback.withLock { state in
            if !state.deliveredSelections.contains(page.pointer.atomID) {
                state.associationPages[page.receipt.id] = (page.pointer.atomID, page.text)
            }
        }
    }

    package func associationBodies(in messages: [LLMMessage]) -> Set<ContextAtomID> {
        let pages = feedback.withLock { $0.associationPages }
        guard !pages.isEmpty else { return [] }
        var ids: Set<ContextAtomID> = []
        func inspect(_ value: JSONValue) {
            switch value {
            case .object(let fields):
                if let receipt = fields["receipt_id"]?.stringValue, let page = pages[receipt],
                   fields["text"] == .string(page.text), fields["atom_id"] == .string(page.id.rawValue) {
                    ids.insert(page.id)
                } else { fields.values.forEach(inspect) }
            case .array(let items): items.forEach(inspect)
            default: break
            }
        }
        for message in messages {
            for case .toolResult(_, let content, false) in message.content where content.contains("receipt_id") {
                if let value = try? JSONValue.parse(Data(content.utf8)) { inspect(value) }
            }
        }
        return ids
    }

    package func recordSelectionDelivery(_ ids: Set<ContextAtomID>) async {
        let first = feedback.withLock { state in
            let first = ids.subtracting(state.deliveredSelections)
            state.deliveredSelections.formUnion(first)
            state.associationPages = state.associationPages.filter { !first.contains($0.value.id) }
            return first
        }
        if !first.isEmpty { await feedbackHandler?(.selection, first.sorted(), [packet.receipt.id]) }
    }

    public func recordExpansion(atomID: ContextAtomID, receiptID: String) async {
        await feedbackHandler?(.expansion, [atomID], [receiptID])
    }

    public func recordDelivery() async {
        let first = feedback.withLock { state in
            let first = !state.deliveryRecorded
            state.deliveryRecorded = true
            return first
        }
        if first { await deliveryHandler?(packet.selectedItems) }
    }

    deinit {
        lease.release()
    }
}
