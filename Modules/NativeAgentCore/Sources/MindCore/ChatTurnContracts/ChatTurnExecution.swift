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
        var pictures: Set<String> = []
        var sheets: [String: (sheet: FileSystemActions.PictureSheet, reader: @Sendable (Turn, String) -> Bool)] = [:]
        var details: [String: FileSystemActions.Original] = [:]
        var awaitingSight: Set<String> = []
        var records: [ToolDispatchRecord] = []
        var pending: JSONValue?
        var pendingID: String?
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
            guard let attached = state.attachedPixels[window], attached.fingerprint == fingerprint else { return nil }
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
    package func forgetPixels(_ imageID: String) {
        state.withLock { state in state.attachedPixels = state.attachedPixels.filter { $0.value.imageID != imageID } }
    }
    package func keepSheet(_ sheet: FileSystemActions.PictureSheet, reader: @escaping @Sendable (Turn, String) -> Bool) {
        state.withLock {
            $0.sheets[sheet.address] = (sheet, reader)
            if sheet.map != nil { $0.awaitingSight.insert(sheet.address) }
        }
    }
    @concurrent package func sheet(_ path: String, turn: Turn, surface: String) async throws -> FileSystemActions.PictureSheet? {
        let prefix = FileSystemActions.Original.prefix
        guard path.hasPrefix(prefix) else { return nil }
        let key = prefix + String(path.dropFirst(prefix.count).prefix { $0 != "/" })
        if let held = state.withLock({ $0.sheets[key] }) {
            return held.reader(turn, surface) ? held.sheet : nil
        }
        return try await turn[FileSystemActions.Listings.self]?.pictures(path, turn: turn, surface: surface)
    }
    package func keepDetail(_ original: FileSystemActions.Original, image: String) {
        let address = FileSystemActions.Original.prefix + image
        state.withLock {
            $0.details[address] = original
            $0.awaitingSight.insert(address)
        }
    }
    package func drawn(_ address: String) -> [FileSystemActions.Original] {
        state.withLock { state in
            if let detail = state.details[address] { return [detail] }
            return state.sheets[address]?.sheet.page.map { $0.original } ?? []
        }
    }
    package func sheetsShown(in messages: [LLMMessage]) -> Set<String> {
        let pending = state.withLock { $0.awaitingSight }
        return pending.isEmpty ? [] : pending.intersection(LocalToolImage.imageNames(messages))
    }
    package func delivered(_ sheets: Set<String>) {
        state.withLock { $0.awaitingSight.subtract(sheets) }
    }
    package func notePicture(_ id: String) { _ = state.withLock { $0.pictures.insert(id) } }
    package func shownPicture(_ id: String) -> String? {
        state.withLock { state in
            state.pictures.contains(id) ? id : state.attachedPixels.values.first { $0.frameID == id }?.imageID
        }
    }
    package func showed(_ id: String) -> Bool { state.withLock { $0.pictures.contains(id) } }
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
    package var waitingForInteraction: Bool { state.withLock { $0.pendingNeed != nil } }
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
            guard state.pendingNeed == nil else { return }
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
