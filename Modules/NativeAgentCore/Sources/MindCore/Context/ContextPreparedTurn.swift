import Synchronization
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ContextPreparedTurn.swift` | Prepared context lease, packet, feedback, what the turn deliberately read, and expansion budget |

public struct ContextFlowBudgetExpansion: Sendable, Equatable {
    public let requestedCharacterBudget: Int
    public let effectiveCharacterBudget: Int
    public let maximumCharacterBudget: Int
    public let mandatoryCharacterBudget: Int
    public let grantedPostMandatoryReserve: Int
}

public final class ContextPreparedTurn: Sendable {
    public let mode: ContextFlowMode
    public let kernel: StablePromptKernel
    public let mirror: RequiredDocumentMirror
    public let packet: ContextPacket
    public let lease: ContextGenerationLease
    public let generation: ContextStoredGeneration
    public let need: NeedSignal
    public let turnTime: Date
    package let renderClock: ContextRenderClock
    public let budgetExpansion: ContextFlowBudgetExpansion?
    private let feedbackHandler: (@Sendable (
        ContextFeedbackSignal,
        [ContextAtomID],
        [String]
    ) async -> Void)?
    private struct Feedback {
        var deliveryRecorded = false
        var standingLines: Set<String> = []
        var expansionPages: [String: (id: ContextAtomID, text: String, whole: Bool)] = [:]
        var deliveredSelections: Set<ContextAtomID> = []
        var memoryRecordProvenance: [String]?
        var atomMemoryRecords: [ContextAtomID: String] = [:]
        var listedMemoryRecords: [ContextAtomID: String] = [:]
        var correctedRecordIDs: Set<String> = []
        var read: Set<ContextAtomID> = []
        var expanded: Set<ContextAtomID> = []
    }
    private let feedback: Mutex<Feedback>
    private let standingRows = Mutex<[Bool]?>(nil)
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
        self.feedback = Mutex(Feedback())
        self.turnTime = turnTime
        self.renderClock = ContextRenderClock(now: turnTime, calendar: MemoryRoot.calendar(in: .current))
        self.budgetExpansion = budgetExpansion
        self.feedbackHandler = feedbackHandler
        self.deliveryHandler = deliveryHandler
    }

    public func verify(_ pointer: ContextAtomPointer) async -> ContextTurnExclusion {
        await verify(generation.atoms(id: pointer.atomID))
    }

    package func verify(_ atoms: [ContextStoredAtom]) async -> ContextTurnExclusion {
        guard let verifier, !atoms.isEmpty else { return ContextTurnExclusion() }
        return await verifier(atoms)
    }

    var standing: [Bool] {
        standingRows.withLock { kept in
            if let kept { return kept }
            let rows = standsForRecall()
            kept = rows
            return rows
        }
    }

    public var selectedMemoryRecordIDs: [String] {
        feedback.withLock { $0.memoryRecordProvenance ?? [] }
    }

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

    package func openedPage(_ page: ContextExpansionResult) async {
        guard !page.text.isEmpty else { return }
        if !ContextSelector.memoryKinds.contains(page.pointer.kind) {
            let id = page.pointer.atomID
            if feedback.withLock({ $0.expanded.insert(id).inserted }) {
                await feedbackHandler?(.expansion, [id], [page.receipt.id])
            }
            return
        }
        feedback.withLock {
            $0.expansionPages[page.receipt.id] = (page.pointer.atomID, page.text, page.receipt.characterOffset == 0 && !page.truncated)
        }
    }

    package func expansionPageReceipts(in messages: [LLMMessage]) -> Set<String> {
        let pages = feedback.withLock { $0.expansionPages }
        guard !pages.isEmpty else { return [] }
        var receipts: Set<String> = []
        func inspect(_ value: JSONValue) {
            switch value {
            case .object(let fields):
                if let receipt = fields["receipt_id"]?.stringValue, let page = pages[receipt],
                   fields["text"] == .string(page.text), fields["atom_id"] == .string(page.id.rawValue) {
                    receipts.insert(receipt)
                }
                fields.values.forEach(inspect)
            case .array(let items): items.forEach(inspect)
            default: break
            }
        }
        for message in messages {
            for case .toolResult(_, let content, false) in message.content where content.contains("receipt_id") {
                if let value = try? JSONValue.parse(Data(content.utf8)) { inspect(value) }
            }
        }
        return receipts
    }

    package func recordPageDelivery(_ receipts: Set<String>) -> Set<ContextAtomID> {
        feedback.withLock { state in
            var opened = Set<ContextAtomID>()
            for receipt in receipts {
                guard let page = state.expansionPages.removeValue(forKey: receipt) else { continue }
                if page.whole {
                    state.read.insert(page.id)
                    opened.insert(page.id)
                }
                state.deliveredSelections.insert(page.id)
            }
            return opened
        }
    }

    package func recordSelectionDelivery(_ ids: Set<ContextAtomID>) {
        feedback.withLock { $0.deliveredSelections.formUnion(ids) }
    }

    package var heldByReading: Set<ContextAtomID> {
        feedback.withLock { $0.read }
    }

    package var delivered: Set<ContextAtomID> {
        feedback.withLock { $0.deliveredSelections }
    }

    package func recordRead(_ atomIDs: Set<ContextAtomID>) {
        feedback.withLock { $0.read.formUnion(atomIDs) }
    }

    var standingLines: Set<String> {
        feedback.withLock { $0.standingLines }
    }

    public func recordDelivery(standing: String = "") async {
        let lines = Set(standing.split(whereSeparator: \.isNewline).map { line in
            TextNormalization.lowercasedWithCollapsedWhitespace(String(line.drop(while: { $0.isWhitespace || $0 == "-" || $0 == "*" })))
        })
        let first = feedback.withLock { state in
            guard !state.deliveryRecorded else { return false }
            state.deliveryRecorded = true
            state.standingLines = lines
            return true
        }
        if first { await deliveryHandler?(packet.selectedItems) }
    }

    deinit {
        lease.release()
    }
}
