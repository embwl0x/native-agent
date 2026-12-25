import AppKit
import Foundation
import NativeAgentShared
// Blueprint: | `TranscriptDocumentController+Sent.swift` | The user's sent messages drawn at Enter in the body's own look, each where the conversation stood then, until its own row is there; one that did not go keeps why, Send again, Edit and Remove under it |

extension TranscriptDocumentController {
    struct SentDrawing: Equatable {
        var sends: [SentMessage]
        var width: Double
        var scale: Double
        var known: Bool
        var opensDocument: Bool
    }

    func drawSent(_ messages: [SentMessage]) {
        guard !quiet else { return }
        let sends = messages.filter(\.isShown)
        let drawing = SentDrawing(sends: sends, width: Double(containerWidth.rounded()), scale: Double(scale), known: version > 0,
                                  opensDocument: newestKnown == nil)
        guard drawing != sentDrawing else { return }
        let nothingSent = sends.isEmpty && sentChips.isEmpty && sentDrawing?.sends.isEmpty != false
        sentDrawing = drawing
        guard !nothingSent else { return }
        let renderer = TranscriptRenderer(width: CGFloat(drawing.width), look: .mac(scale: CGFloat(drawing.scale)))
        let day = Calendar.current.startOfDay(for: Date())
        var chips = sentChips.filter { chip in
            knowsMessage(String(chip.key[..<(chip.key.lastIndex(of: "@") ?? chip.key.endIndex)])) && data.things[chip.key] == nil
        }
        var rows: [Sent] = []
        let known = drawing.known ? Set(knownBlocks.map(\.messageID)) : nil
        var held: [String: SentMessageHold] = [:]
        var previous = newestKnown
        do {
            for send in sends {
                let id = send.id
                for (position, attachment) in send.attachments.enumerated() {
                    chips[TranscriptAttachmentKind(type: attachment.transcriptType).blockID(messageID: id, index: position)] = attachment
                }
                let words = TranscriptBuilder.sentBlocks(messageID: id, text: send.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                                          attachmentTypes: send.attachments.map(\.transcriptType), inHand: send.inHand, after: previous)
                previous = words.last ?? previous
                var foot: [TranscriptBlock] = []
                if let hold = send.held {
                    let block = TranscriptBlock(id: id + "@held", messageID: id, role: "user", kind: .attachment(.trouble), source: hold.words,
                                                lead: .paragraph, foldGroup: nil)
                    held[block.id] = hold
                    foot.append(block)
                }
                rows.append(Sent(id: id, after: appModel?.sentAnchor(id, known: known), words: try words.map { try renderer.prepared($0, relativeTo: day) },
                                 foot: try foot.map { try renderer.prepared($0, relativeTo: day) }))
            }
        } catch {
            model.pressIssue = "Your message could not be drawn: " + error.localizedDescription
            return
        }
        sentChips = chips
        sentHeld = held
        if let environment { attachments.update(hostedData, environment: environment, columnWidth: replyWidth) }
        showSent(rows)
    }

    var hostedData: TranscriptAttachmentData {
        var hosted = data
        hosted.sent = sentChips
        hosted.held = sentHeld
        return hosted
    }
}
