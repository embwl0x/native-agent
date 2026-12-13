import AppKit
import Foundation
import NativeAgentShared
// Blueprint: | `TranscriptDocumentController+Sent.swift` | The user's sent messages drawn at Enter in the body's own look, after the document's end, until the conversation carries them |

extension TranscriptDocumentController {
    struct SentDrawing: Equatable {
        var sends: [SendRequest]
        var width: Double
        var scale: Double
        var opensDocument: Bool
    }

    func drawSent(_ sends: [SendRequest]) {
        guard !quiet else { return }
        let drawing = SentDrawing(sends: sends, width: Double(containerWidth.rounded()), scale: Double(scale), opensDocument: shown.blocks.isEmpty)
        guard drawing != sentDrawing else { return }
        sentDrawing = drawing
        let renderer = TranscriptRenderer(width: CGFloat(drawing.width), look: .mac(scale: CGFloat(drawing.scale)))
        let day = Calendar.current.startOfDay(for: Date())
        var chips = sentChips.filter { chip in index[chip.key] != nil && !data.attachments.contains { $0.id == chip.key } }
        var rows: [[TranscriptRenderedParagraph]] = []
        var previous = shown.blocks.last
        do {
            for send in sends {
                guard let id = send.messageID else { continue }
                for (position, attachment) in send.attachments.enumerated() {
                    chips[TranscriptAttachmentKind(type: attachment.transcriptType).blockID(messageID: id, index: position)] = attachment
                }
                let blocks = TranscriptBuilder.sentBlocks(messageID: id, text: send.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                                          attachmentTypes: send.attachments.map(\.transcriptType), after: previous)
                previous = blocks.last ?? previous
                rows.append(try blocks.map { try renderer.prepared($0, relativeTo: day) })
            }
        } catch {
            model.pressIssue = "Your message could not be drawn: " + error.localizedDescription
            return
        }
        sentChips = chips
        if let environment { attachments.update(hostedData, environment: environment, columnWidth: replyWidth) }
        showSent(rows)
    }

    var hostedData: TranscriptAttachmentData {
        var hosted = data
        hosted.sent = sentChips
        return hosted
    }
}
