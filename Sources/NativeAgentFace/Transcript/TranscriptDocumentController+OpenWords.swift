import AppKit
import Foundation
import NativeAgentShared
// Blueprint: | `TranscriptDocumentController+OpenWords.swift` | Words that stand for something open, in the window: the one under the pointer with the line that says how it stands, a web link, in a message still going too, with where it goes when its words do not say it, the thing's own row opened and closed beneath them and read again when it changed, the place of what a turn changed, and a change taken back by the user |

extension TranscriptDocumentController {
    func hint(atViewPoint point: NSPoint) -> TranscriptOpenHint? {
        guard let link = textView.link(at: point) else { return nil }
        let anchor = hostPoint(NSPoint(x: link.line.minX, y: link.line.maxY + 2))
        if let id = TranscriptOwnLink.open.id(link.value) {
            return block(atViewPoint: point).flatMap { position in OpenWords.marks(in: shown.blocks[position]).first { $0.id == id } }
                .map { TranscriptOpenHint(says: $0.says, waits: $0.waits, anchor: anchor) }
        }
        return ChatLinkPolicy.address(link.value, saidAs: link.words).map { TranscriptOpenHint(says: $0, waits: false, anchor: anchor) }
    }

    func openWords(in range: NSRange) -> OpenWords.Mark? {
        var found: OpenWords.Mark?
        storage.enumerateAttribute(.link, in: range) { value, run, stop in
            guard let value, let id = TranscriptOwnLink.open.id(value), let position = block(atCharacter: run.location) else { return }
            found = OpenWords.marks(in: shown.blocks[position]).first { $0.id == id }
            if found != nil { stop.pointee = true }
        }
        return found
    }

    func toggleOpenWords(_ id: String, atCharacter character: Int) {
        guard let position = block(atCharacter: character) else { return }
        let group = TranscriptBlockID.open(shown.blocks[position].messageID, id)
        setFold(group, open: !folds.openFolds.contains(group))
    }

    func readOpenWords(changedBy step: TranscriptPressStep) {
        guard step.issue == nil, !folds.openFolds.isEmpty else { return }
        for edit in step.edits {
            for paragraph in edit.inserted {
                for mark in OpenWords.marks(in: paragraph.block) {
                    let group = TranscriptBlockID.open(paragraph.block.messageID, mark.id)
                    if folds.openFolds.contains(group) { attachments.readAgain(group) }
                }
            }
        }
    }

    func openThings(_ id: String) async throws -> [FaceResolvedAttachment] {
        try await things(.readOpenWords(id: id))
    }

    func go(to place: String) {
        guard let appModel else { return }
        let session = sessionID
        Task {
            do { try await MacFaceLinks.followOwn(place, appModel) { model.activityTarget = $0 } }
            catch { showToast(error.localizedDescription, from: session) }
        }
    }

    func takeBack(atCharacter character: Int) {
        guard let position = block(atCharacter: character), case .change(let change) = shown.blocks[position].kind else { return }
        takeBack(change)
    }

    func takeBack(_ change: TranscriptChange) {
        guard let client = appModel?.client else { return }
        let session = sessionID
        Task {
            do {
                switch try await client.act(.takeBack(session: session, change: change)) {
                case .acknowledged: break
                case .result(.string(let words)): showToast(words, from: session)
                case .failed(let failure), .refused(let failure): throw failure
                default: throw FaceActReply.unexpectedTranscript
                }
            } catch { showToast(error.localizedDescription, from: session) }
        }
    }

    func openWordsActions() -> [NSAccessibilityCustomAction] {
        shown.blocks[viewportPositions].flatMap { block in
            OpenWords.marks(in: block).map { mark in
                let group = TranscriptBlockID.open(block.messageID, mark.id)
                return NSAccessibilityCustomAction(name: (folds.openFolds.contains(group) ? "Close " : "Open ") + mark.says) { [weak self] in
                    guard let self else { return false }
                    setFold(group, open: !folds.openFolds.contains(group))
                    return true
                }
            }
        }
    }
}
