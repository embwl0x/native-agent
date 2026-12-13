import Synchronization
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ChatTurnExecution.swift` | `ChatTurnExecution` class |

package final class ChatTurnExecution: Sendable {
    private struct State {
        var waiting = false
        var filedPromise = false
        var attachedPixels: [String: (fingerprint: String, frameID: String, image: String, imageID: String)] = [:]
        var replyImages: [(id: String, block: LLMContentBlock)] = []
        var records: [ToolDispatchRecord] = []
        var pending: JSONValue?
        var pendingID: String?
        var pendingInteraction: String?
        var pendingNeed: InlineInteraction?
        var waitingRow: String?
        var waitingRowSynthesized = false
        var streamSuffix: String?
    }
    private let state = Mutex(State())
    private let invocationRow: CognitiveMechanicalRowKind?
    package init(mechanicalRow: CognitiveMechanicalRowKind? = nil) {
        self.invocationRow = mechanicalRow
    }
    package var transcriptRowKind: CognitiveMechanicalRowKind? { invocationRow }
    package var hasFiledPromise: Bool { state.withLock { $0.filedPromise } }
    package func noteFiledPromise() { state.withLock { $0.filedPromise = true } }
    package func statusDetail(_ detail: String?) -> String? {
        let text = detail ?? ""
        return text.isEmpty ? nil : text
    }
    package func attachedPixelFrame(window: String, fingerprint: String) -> (frameID: String, imageID: String)? {
        state.withLock { state in
            guard let attached = state.attachedPixels[window], attached.fingerprint == fingerprint,
                  state.replyImages.contains(where: { $0.id == attached.imageID }) else { return nil }
            return (attached.frameID, attached.imageID)
        }
    }
    package func notePixelsAttached(window: String, fingerprint: String, frameID: String, image: String? = nil) {
        state.withLock { state in
            if let image {
                state.attachedPixels[window] = (fingerprint, frameID, image, frameID)
            } else {
                state.attachedPixels[window]?.frameID = frameID
            }
        }
    }
    package func keepPixels(_ images: Set<String>) {
        state.withLock { state in
            state.attachedPixels = state.attachedPixels.filter { images.contains($0.value.image) }
        }
    }
    package func keepReplyImages(_ images: [(id: String, block: LLMContentBlock)]) {
        guard !images.isEmpty else { return }
        state.withLock { $0.replyImages = Array(($0.replyImages + images).suffix(LocalToolImage.roundImages)) }
    }
    package func replyImage(_ id: String) -> LLMContentBlock? {
        state.withLock { $0.replyImages.last { $0.id == id }?.block }
    }
    package var toolRecords: [ToolDispatchRecord] { state.withLock { $0.records } }
    package func keepTools(_ values: [ToolDispatchRecord]) { state.withLock { $0.records += values } }
    package var pendingApproval: JSONValue? { state.withLock { $0.pending } }
    package var pendingApprovalID: String? { state.withLock { $0.pendingID } }
    package func keepApproval(id: String, _ value: JSONValue) {
        state.withLock { state in
            state.pending = value; state.pendingID = id; state.waiting = true
        }
    }
    package var waitingForApproval: Bool { state.withLock { $0.waiting } }
    package func waitForApproval() { state.withLock { $0.waiting = true } }

    package var waitingInteraction: InlineInteraction? { state.withLock { $0.pendingNeed } }
    package var waitingForInteraction: Bool { state.withLock { $0.pendingInteraction != nil } }
    package var waitingTranscriptRow: String? { state.withLock { $0.waitingRow } }
    package func keepWaitingRow(_ row: String, synthesized: Bool = false) {
        state.withLock { state in
            state.waitingRow = row
            state.waitingRowSynthesized = synthesized
        }
    }
    package var waitingTranscriptRowIsSynthesized: Bool {
        state.withLock { state in
            return state.waitingRow != nil && state.waitingRowSynthesized
        }
    }
    package func waitForInteraction(_ need: InlineInteraction) {
        state.withLock { state in
            guard state.pendingInteraction == nil else { return }
            state.pendingInteraction = need.id
            state.pendingNeed = need
        }
    }

    package static func waitingReply(visible: String, turn: Turn) -> String {
        let prose = visible.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let execution = turn.execution,
              let need = execution.waitingInteraction
        else { return prose }
        let row = prose.isEmpty ? need.cardLaneProse : prose
        execution.keepWaitingRow(row, synthesized: prose.isEmpty)
        guard turn.replyIsTextOnly else { return row }
        let spoken = need.textLaneProse
        guard !spoken.isEmpty else { return prose }
        let suffix = prose.isEmpty ? spoken : "\n\n" + spoken
        execution.keepStreamSuffix(suffix)
        return prose + suffix
    }

    package func keepStreamSuffix(_ text: String) {
        state.withLock { state in
            state.streamSuffix = text
        }
    }
    package func takeStreamSuffix() -> String? {
        state.withLock { state in
            defer { state.streamSuffix = nil }
            return state.streamSuffix
        }
    }

    package func transcriptReply(_ reply: String) -> String {
        waitingTranscriptRow ?? reply
    }

    package var transcriptReplyIsCardLane: Bool {
        waitingTranscriptRowIsSynthesized
    }
}
