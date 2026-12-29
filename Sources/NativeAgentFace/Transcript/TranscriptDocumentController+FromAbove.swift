import AppKit
import NativeAgentShared
// Blueprint: | `TranscriptDocumentController+FromAbove.swift` | What seeing the talk from above needs of the page: the pinch on it, which row is under a place on it, its sittings asked of the body, and a sitting opened with its first words standing where they were pressed, no lower than a third of the way down |

extension TranscriptDocumentController {
    var seenFromAbove: Bool { presentation == "conversation" && print != nil && !pendingOpen }

    func pinch(_ event: NSEvent) -> Bool {
        guard seenFromAbove, let above = handle?.above else { return false }
        switch event.phase {
        case .began, .changed: above.pull(event.magnification, at: textView.convert(event.locationInWindow, from: nil).y)
        case .ended, .cancelled: above.letGoPull()
        default: break
        }
        return true
    }

    func height(of y: CGFloat) -> CGFloat {
        guard clip.bounds.height > 0 else { return 0.5 }
        return min(1, max(0, (y - clip.bounds.minY) / clip.bounds.height))
    }

    func row(at y: CGFloat) -> Int {
        let point = NSPoint(x: textView.textContainerOrigin.x + containerWidth / 2, y: y)
        guard let block = block(atViewPoint: point) ?? recordPlace()?.block, shown.blocks.indices.contains(block) else { return .max }
        return shown.blocks[...block].reversed().lazy.compactMap { self.held?.place(of: $0.messageID) }.first ?? .max
    }

    func sittings() async throws -> [TalkSitting] {
        guard let client = appModel?.client else {
            throw PartCallError(code: "window_connecting", message: "This window is still connecting. Try again in a moment.")
        }
        switch try await client.act(.readSittings(session: sessionID)) {
        case .sittings(let sittings): return sittings
        case .failed(let failure), .refused(let failure): throw failure
        default: throw FaceActReply.unexpectedTranscript
        }
    }

    func open(_ sitting: String, under top: CGFloat) {
        let room = max(0, readingBottom - readingTop)
        let depth = min(max(top - restingTop, TranscriptMetrics.topFade + NativeAgentSpacing.xl), room / 3)
        reveal(TranscriptReveal(session: sessionID, message: sitting, depth: depth))
    }
}
