import AppKit
import Foundation
import NativeAgentShared

// Blueprint: | `TranscriptDocumentController+Find.swift` | Finding in the transcript: the ask to the body, where a found place stands in the drawn text or inside a hosted view, going there and back, marking what is in sight, and the room at the document's top the find line stands in, made and taken back without moving the line being read |

extension TranscriptDocumentController {
    struct FindLanding {
        let range: NSRange
        let depth: CGFloat
        let passage: String
    }

    struct Finding {
        var room: CGFloat = 0
        var moves = false
        var marks: TranscriptFindMarks?
        var marked: TranscriptFindSpot?
        var corrects: TranscriptFindSpot?
        var landed: (spot: TranscriptFindSpot, frame: CGRect)?
        var words: FindWords?
        var places: [String: (kind: TranscriptBlock.Kind, places: [NSRange])] = [:]
    }

    func findPlaces(_ words: String, held: TranscriptFindAnswer?) async throws -> TranscriptFindAnswer {
        guard let client = appModel?.client else {
            throw PartCallError(code: "window_connecting", message: "This window is still connecting. Try again in a moment.")
        }
        var known = held?.id
        while true {
            try Task.checkCancellation()
            switch try await client.act(.findInTranscript(TranscriptFindAsk(session: sessionID, reader: readerID, words: words, known: known))) {
            case .transcriptFind(let answer):
                if let whole = answer.completed(by: held) { return whole }
                guard known != nil else { throw TranscriptFaceReply.unexpected }
                known = nil
            case .failed(let failure), .refused(let failure): throw failure
            default: throw TranscriptFaceReply.unexpected
            }
        }
    }

    func dropFind() {
        forgetFind()
        makeFindRoom(0)
        guard print != nil else { return }
        Task { _ = try? await findPlaces("", held: nil) }
    }

    func forgetFind() {
        forgetFindReveal()
        finding.corrects = nil
        finding.landed = nil
        markFound()
    }

    func show(_ spot: TranscriptFindSpot) {
        reveal(TranscriptReveal(session: sessionID, message: spot.message, passage: nil, spot: spot))
    }

    func stand(again place: TranscriptPlace?) {
        guard let place else { return goToLatest() }
        pendingReveal = nil
        pendingPlace = place
        restorePlace()
    }

    @discardableResult
    func forgetFindReveal() -> Bool {
        guard pendingReveal?.spot != nil else { return false }
        forgetReveal()
        return true
    }

    func forgetReveal() {
        pendingReveal = nil
        model.waitingForCompleteDocument = asksForHistory
    }

    func readerTookOver() {
        guard !finding.moves else { return }
        finding.corrects = nil
        holding.row = nil
        handle?.find.readerMoved()
    }

    func findMove(_ middle: CGFloat) {
        guard !findBand.contains(middle) else { return }
        finding.moves = true
        defer { finding.moves = false }
        readerMove { center(middle) }
    }

    private func places(in block: TranscriptBlock, of words: FindWords) -> [NSRange] {
        if finding.words != words {
            finding.words = words
            finding.places = [:]
        }
        if let held = finding.places[block.id], held.kind == block.kind { return held.places }
        let places = TranscriptFindText(block).map { text in text.places(of: words).map(text.range) } ?? []
        finding.places[block.id] = (block.kind, places)
        return places
    }

    func isAway(_ drawing: ViewDrawing) -> Bool {
        let slot = appModel?.face.slot(.page(drawing.page)).value(as: PartFaceSnapshot.self)
        return slot?.version == drawing.view.showing && slot?.host != nil
    }

    func landing(on spot: TranscriptFindSpot, at position: Int) -> FindLanding? {
        let block = shown.blocks[position]
        let own: TranscriptFindText? = if case .attachment = block.kind { attachments.box(block.id)?.findText } else { TranscriptFindText(block) }
        guard let words = handle?.find.found, let text = own else { return nil }
        let places = text.places(of: words)
        guard places.indices.contains(spot.ordinal) else { return nil }
        let place = places[spot.ordinal], piece = text.pieces[place.piece], range = text.range(place)
        let passage = Self.passage(piece.text, around: place.range.location)
        guard case .attachment(let ref) = block.kind else {
            return FindLanding(range: NSRange(location: start(position) + range.location, length: range.length), depth: 0.5, passage: passage)
        }
        let depth: CGFloat = if case .table(let table) = ref, case .cell(let cell) = piece.source.kind, table.columnCount > 0 {
            (CGFloat(cell / table.columnCount) + 0.5) / CGFloat(table.rows.count + 1)
        } else { (CGFloat(range.location) + 0.5) / CGFloat(max(1, text.length)) }
        return FindLanding(range: NSRange(location: start(position), length: lengths[position]), depth: min(depth, 1), passage: passage)
    }

    func findSpot(at character: Int, for words: FindWords) -> TranscriptFindSpot? {
        guard let position = block(atCharacter: character), shown.blocks.indices.contains(position) else { return nil }
        let block = shown.blocks[position]
        if case .attachment = block.kind { return nil }
        let inside = character - start(position)
        guard let ordinal = places(in: block, of: words).firstIndex(where: { NSMaxRange($0) > inside && $0.location <= inside + 1 }) else { return nil }
        return TranscriptFindSpot(message: block.messageID, block: block.id, ordinal: ordinal)
    }

    func rects(of range: NSRange) -> [CGRect] {
        guard let from = location(at: range.location), let to = location(at: NSMaxRange(range)),
              let words = NSTextRange(location: from, end: to) else { return [] }
        var rects: [CGRect] = []
        layout.enumerateTextSegments(in: words, type: .standard, options: .rangeNotRequired) { _, segment, _, _ in
            if segment.width > 0 { rects.append(segment) }
            return true
        }
        return rects
    }

    func markFound() {
        guard let find = handle?.find, find.isOpen, let words = find.found, !pendingOpen else {
            finding.marks?.removeFromSuperview()
            finding.marks = nil
            finding.marked = nil
            return
        }
        let marks = finding.marks ?? TranscriptFindMarks()
        if marks.superview !== textView {
            marks.frame = textView.bounds
            textView.addSubview(marks)
            finding.marks = marks
        }
        let origin = textView.textContainerOrigin
        var soft: [CGRect] = [], current: [CGRect] = []
        for position in viewportPositions {
            let block = shown.blocks[position]
            if case .attachment = block.kind { continue }
            guard !hiddenLive.contains(block.id), block.foldGroup.map({ folds.openFolds.contains($0) }) != false else { continue }
            for (ordinal, place) in places(in: block, of: words).enumerated() where NSMaxRange(place) <= lengths[position] {
                let drawn = rects(of: NSRange(location: start(position) + place.location, length: place.length))
                    .map { $0.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2, dy: 0) }
                if find.spot?.block == block.id, find.spot?.ordinal == ordinal { current += drawn } else { soft += drawn }
            }
        }
        let arrives = !current.isEmpty && finding.marked != find.spot
        if arrives || find.spot == nil { finding.marked = find.spot }
        marks.mark(soft: soft, current: current, arrives: arrives, reduceMotion: NativeAgentMotion.reducesMotion)
    }

    func foundLanded(_ blockID: String, _ landing: FindMarks.Landing, _ frame: CGRect) {
        guard let spot = handle?.find.spot, spot.block == blockID, spot.ordinal == landing.place else { return }
        if attachments.turning?.blockID == blockID {
            return attachments.turns(blockID, seeking: true) { [weak self] in self?.foundLanded(blockID, landing, frame) }
        }
        finding.landed = (spot, frame)
        guard finding.corrects == spot, !pendingOpen, let host = attachments.view(blockID) else { return }
        finding.corrects = nil
        findMove(host.frame.minY + frame.midY)
    }

    var restingTop: CGFloat { scrollView.contentInsets.top - finding.room }

    func makeFindRoom(_ room: CGFloat) {
        guard finding.room != room else { return }
        let insets = scrollView.contentInsets, top = restingTop, stood = clip.bounds.minY
        moving {
            finding.room = room
            (clip as? TranscriptClipView)?.room = room
            scrollView.contentInsets = NSEdgeInsets(top: top + room, left: insets.left, bottom: insets.bottom, right: insets.right)
            scroll(toOriginY: stood)
        }
        scrollView.updateFade()
    }

    func endOrigin(_ end: CGFloat) -> CGFloat {
        let origin = end + scrollView.contentInsets.bottom - clip.bounds.height
        return origin < -restingTop ? min(max(clip.bounds.minY, -scrollView.contentInsets.top), -restingTop) : origin
    }

    private var findBand: ClosedRange<CGFloat> {
        let top = readingTop + finding.room
        return top...max(top, readingBottom - NativeAgentSpacing.xl)
    }

    func center(_ y: CGFloat) {
        let reading = clip.bounds.height - scrollView.contentInsets.top - scrollView.contentInsets.bottom
        scroll(toOriginY: y - scrollView.contentInsets.top - reading / 2)
        layout.textViewportLayoutController.layoutViewport()
    }

    private static func passage(_ text: String, around start: Int) -> String {
        let text = text as NSString
        let near = NSIntersectionRange(NSRange(location: max(0, start - 60), length: 160), NSRange(location: 0, length: text.length))
        return near.length > 0 ? text.substring(with: text.rangeOfComposedCharacterSequences(for: near)) : ""
    }
}
