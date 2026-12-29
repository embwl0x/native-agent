import Foundation
import NativeAgentShared
// Blueprint: | `MobileTranscriptController+Window.swift` | The rows kept for this press, how many more to ask for and commands waiting for all the supplied rows |

extension MobileTranscriptController {
    @MainActor
    struct RowWindow {
        private var stride = 0
        private(set) var limit = 0
        private(set) var heldIDs: Set<String> = []
        private var heldRows = 0
        var tailRow: String?
        private(set) var printed: Int?
        private(set) var complete = false
        typealias Action = @MainActor () -> Void
        var destination: Action?
        var selection: Action?
        var copy: Action?
        private(set) var pending = false

        var canExtend: Bool { !complete && printed == limit && stride > 0 && limit < Int.max }

        mutating func open(_ geometry: TranscriptReaderGeometry) -> Int? {
            guard let count = Int(exactly: ceil(geometry.viewportHeight / max(1, geometry.scale))) else { return nil }
            if stride == 0 {
                stride = max(64, count)
                limit = pending ? Int.max : stride
            }
            return max(1, count)
        }

        mutating func hold(_ prepared: MobileTranscriptPreparation.Prepared) {
            heldIDs = prepared.held
            heldRows = prepared.heldRows
        }

        mutating func extend() {
            let held = max(limit, heldRows)
            limit = held + min(Int.max - held, stride)
        }

        mutating func latest() { limit = stride }

        mutating func requireAll() -> Bool {
            guard !pending else { return false }
            pending = true
            guard stride > 0 else { return false }
            limit = Int.max
            return true
        }

        mutating func take(_ step: TranscriptPressStep) {
            complete = step.complete
            printed = step.pageRows
        }

        mutating func cancelSelection() {
            selection = nil
            copy = nil
        }

        mutating func cancel() {
            pending = false
            destination = nil
            cancelSelection()
        }
    }

    func settleCommands() {
        guard documentComplete, rowWindow.pending else { return }
        let waiting = rowWindow
        rowWindow.cancel()
        guard isSeen else { return }
        waiting.destination?()
        waiting.selection?()
        waiting.copy?()
    }

    var documentComplete: Bool { rowWindow.complete }
    var printedRows: Int? { rowWindow.printed }
    var hasPendingDocumentCommand: Bool { rowWindow.pending }

    func withWholeDocument() {
        if !documentComplete, rowWindow.requireAll() { resubmit() }
    }
}
