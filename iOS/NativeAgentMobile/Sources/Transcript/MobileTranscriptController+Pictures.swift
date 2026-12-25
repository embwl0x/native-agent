import NativeAgentShared
import UIKit
// Blueprint: | `MobileTranscriptController+Pictures.swift` | The pictures near what is on the screen, decoded off the main thread before the finger brings them into sight |

extension MobileTranscriptController {
    private static let screensAhead = 3

    func readyPictures() {
        guard !data.undecoded.isEmpty, let seen = viewportBand(wide: false) else { return }
        let ahead = Self.screensAhead * max(1, seen.count)
        let near = max(0, seen.lowerBound - ahead)..<min(shown.blocks.count, seen.upperBound + ahead)
        for place in shown.blocks[near].flatMap(Self.pictures).filter(data.undecoded.contains) {
            data.undecoded.remove(place)
            guard let shown = summary(at: place) else { continue }
            Task { [weak self] in
                guard let picture = await shown.decodedPicture() else { return }
                self?.draw(picture, at: place, from: shown.base64)
            }
        }
    }

    private func draw(_ picture: UIImage, at place: TranscriptAttachmentData.Place, from base64: String?) {
        guard let shown = summary(at: place), shown.base64 == base64 else { return }
        MobileTranscriptPreparation.keep(picture, at: place, from: base64)
        data.pictures[place] = picture
        attachments.update(data, columnWidth: attachments.columnWidth)
    }

    private func summary(at place: TranscriptAttachmentData.Place) -> ChatAttachmentSummary? {
        guard let held = data.messages[place.message]?.attachments, held.indices.contains(place.index) else { return nil }
        return held[place.index]
    }

    private static func pictures(_ block: TranscriptBlock) -> [TranscriptAttachmentData.Place] {
        guard case .attachment(let ref) = block.kind else { return [] }
        return switch ref {
        case .image(let message, let index), .file(let message, let index): [.init(message: message, index: index)]
        case .images(let message, let indices): indices.map { .init(message: message, index: $0) }
        default: []
        }
    }
}
