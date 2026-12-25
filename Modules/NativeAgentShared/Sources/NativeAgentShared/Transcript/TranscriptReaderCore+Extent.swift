import CoreGraphics
import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Extent.swift` | The reader's place in the whole conversation and the way back from a place asked for: what the scroller shows, the paragraph its thumb was put on, the day it is in, heights kept as paragraphs leave the document |

extension TranscriptReaderCore {
    public func conversationReading(top: CGFloat, document: CGFloat, viewport: CGFloat) -> (value: Double, proportion: CGFloat) {
        let window = extentWindow(document)
        return extent.reading(top: top, viewport: viewport, in: window)
    }

    public func conversationPlace(at value: Double, document: CGFloat, viewport: CGFloat) -> TranscriptConversationPlace {
        let window = extentWindow(document)
        let place = extent.place(at: value, viewport: viewport, in: window)
        guard case .document(let top) = place, !holdsEnd, top + viewport > document, let stretch,
              let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: top - textOrigin.y)),
              let block = section(atCharacter: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
        else { return place }
        guard let frame = blockFrame(block) else { return place }
        let part = frame.height > 0 ? (top - textOrigin.y - frame.minY) / frame.height : 0
        return .paragraph(stretch.held.lowerBound + block, part: min(1, max(0, part)))
    }

    public func blockFrame(_ position: Int) -> CGRect? {
        guard lengths.indices.contains(position),
              let from = location(at: start(position)),
              let end = content.location(from, offsetBy: max(0, lengths[position] - 1)),
              let first = layout.textLayoutFragment(for: from),
              let last = layout.textLayoutFragment(for: end) else { return nil }
        return first.layoutFragmentFrame.union(last.layoutFragmentFrame)
    }

    public func day(at place: TranscriptConversationPlace) -> Date? {
        guard let stretch else { return nil }
        let position: Int
        switch place {
        case .unread: return nil
        case .end: position = stretch.paragraphs.count - 1
        case .paragraph(let at, _): position = at
        case .document(let top):
            guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, top - textOrigin.y))),
                  let block = section(atCharacter: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
            else { return nil }
            position = stretch.held.lowerBound + block
        }
        guard stretch.paragraphs.indices.contains(position) else { return nil }
        let first = stretch.segment(of: position).lowerBound
        for paragraph in stretch.paragraphs[first...position].reversed() {
            if case .gap(let date) = paragraph.block.kind { return date }
        }
        return stretch.joints.first { $0.at == first }?.joint.day
    }

    public func holdParagraph(_ position: Int) -> Int? {
        guard let stretch, stretch.paragraphs.indices.contains(position) else { return nil }
        let id = stretch.paragraphs[position].block.id
        return hold(joined(stretch.around(position, open: folds.openFolds), in: stretch)) ? index[id] : nil
    }

    private func extentWindow(_ document: CGFloat) -> TranscriptConversationExtent.Window {
        guard let stretch else { return .init(held: 0..<0, height: document) }
        extent.settle(stretch.paragraphs, open: folds.openFolds)
        return .init(held: stretch.held, height: document)
    }

    func measureHeld(leaving target: Range<Int>) {
        guard let held = stretch?.held else { return }
        let kept = target.clamped(to: held)
        for part in kept.isEmpty ? [held] : [held.lowerBound..<kept.lowerBound, kept.upperBound..<held.upperBound] where !part.isEmpty {
            guard let from = location(at: start(part.lowerBound - held.lowerBound)) else { continue }
            var measuring: Int?
            var height: CGFloat = 0
            _ = layout.enumerateTextLayoutFragments(from: from, options: []) { fragment in
                let character = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
                guard let block = section(atCharacter: character), held.lowerBound + block < part.upperBound else { return false }
                guard self.block(atCharacter: character) != nil else { return true }
                if fragment.state == .layoutAvailable {
                    if measuring != block {
                        if let measuring { extent.measure(held.lowerBound + measuring, height: height) }
                        measuring = block
                        height = 0
                    }
                    height += fragment.layoutFragmentFrame.height
                }
                return true
            }
            if let measuring { extent.measure(held.lowerBound + measuring, height: height) }
        }
    }
}
