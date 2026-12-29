import CoreGraphics
import Foundation
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptRenderer+Direction.swift` | The direction of each paragraph, list tabs from its leading edge, code in logical order and the user's paragraphs in one trailing bubble through a width change |

public enum TranscriptDirection {
    public static let rightToLeft = Locale.Language(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
        .characterDirection == .rightToLeft
    public static var layout: LayoutDirection { rightToLeft ? .rightToLeft : .leftToRight }
    public static var trailing: NSTextAlignment { rightToLeft ? .left : .right }

    private static let strong = try! NSRegularExpression(pattern: #"(\p{bc=R}|\p{bc=AL})|\p{bc=L}"#)

    static func layout(of header: [String]) -> LayoutDirection {
        for text in header {
            let range = NSRange(location: 0, length: text.utf16.count)
            if let direction = first(in: text, range: range) {
                return direction == .rightToLeft ? .rightToLeft : .leftToRight
            }
        }
        return layout
    }

    static func first(in text: String, range: NSRange) -> NSWritingDirection? {
        guard let first = strong.firstMatch(in: text, range: range) else { return nil }
        return first.range(at: 1).location == NSNotFound ? .leftToRight : .rightToLeft
    }
}

extension TranscriptRenderer {
    static let logicalOrder = [NSWritingDirection.leftToRight.rawValue | NSWritingDirectionFormatType.override.rawValue]

    private static func direction(in body: NSAttributedString, text: String, range: NSRange) -> NSWritingDirection {
        var at = range.location
        while at < range.upperBound {
            var part = NSRange()
            let code = unsafe body.attribute(.writingDirection, at: at, longestEffectiveRange: &part, in: range)
            if code == nil, let first = TranscriptDirection.first(in: text, range: part) { return first }
            at = part.upperBound
        }
        let startsInCode = unsafe body.attribute(.writingDirection, at: range.location, effectiveRange: nil) != nil
        return TranscriptDirection.rightToLeft && !startsInCode ? .rightToLeft : .leftToRight
    }

    static func directed(_ base: NSParagraphStyle, _ direction: NSWritingDirection) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(base)
        style.baseWritingDirection = direction
        return style
    }

    func direct(_ body: NSMutableAttributedString, block: TranscriptBlock, attributes: inout [NSAttributedString.Key: Any]) {
        guard let base = attributes[.paragraphStyle] as? NSParagraphStyle else { return }
        var markers: [Int: CGFloat] = [:]
        let bubble: Bool
        switch block.kind {
        case .user(let runs, _, _):
            bubble = true
            var offset = 0
            for run in runs {
                if run.listPrefix { markers[offset] = ceil((run.text as NSString).size(withAttributes: [.font: look.body]).width) }
                offset += run.text.utf16.count
            }
        case .reply(let runs, _), .heading(let runs):
            guard runs.contains(where: \.code) || TranscriptDirection.rightToLeft ||
                    body.mutableString.paragraphRange(for: NSRange(location: 0, length: 0)).length < body.length else { return }
            bubble = false
        case .listItem, .quote, .foldHeadline, .hand: bubble = false
        default: return
        }
        let text = body.string
        let string = text as NSString
        var from = 0
        while from < body.length {
            let range = string.paragraphRange(for: NSRange(location: from, length: 0))
            let first = from == 0, last = range.upperBound == body.length
            let direction = Self.direction(in: body, text: text, range: range)
            let style = Self.directed(base, direction)
            if !first {
                body.removeAttribute(TranscriptKey.topGap, range: range)
                attributes[TranscriptKey.topGap] = nil
            }
            if bubble {
                Self.seat(style, in: base, hanging: markers[from] ?? 0)
                let mask: Int = (first ? 1 : 0) | (last ? 2 : 0)
                let edges = NSNumber(value: mask)
                body.addAttribute(TranscriptKey.bubbleEdges, value: edges, range: range)
                attributes[TranscriptKey.bubbleEdges] = edges
            } else if case .hand = block.kind {
                Self.seat(style, in: base, hanging: 0)
            } else if case .listItem = block.kind, first {
                let rtl = direction == .rightToLeft
                style.tabStops = [
                    NSTextTab(textAlignment: rtl ? .left : .right, location: base.headIndent - look.listMarkerGap, options: [:]),
                    NSTextTab(textAlignment: rtl ? .right : .left, location: base.headIndent, options: [:])
                ]
            } else {
                style.firstLineHeadIndent = style.headIndent
            }
            body.addAttribute(.paragraphStyle, value: style, range: range)
            attributes[.paragraphStyle] = style
            from = range.upperBound
        }
    }

    private static func seat(_ style: NSMutableParagraphStyle, in base: NSParagraphStyle, hanging: CGFloat) {
        let opposite = (style.baseWritingDirection == .rightToLeft) != TranscriptDirection.rightToLeft
        style.firstLineHeadIndent = opposite ? -base.tailIndent : base.headIndent
        style.headIndent = style.firstLineHeadIndent + hanging
        style.tailIndent = opposite ? -base.headIndent : base.tailIndent
    }

    static func refit(_ text: NSMutableAttributedString, range: NSRange, to base: NSParagraphStyle) {
        unsafe text.enumerateAttribute(.paragraphStyle, in: range) { value, part, _ in
            guard let previous = value as? NSParagraphStyle else { return }
            let style = directed(base, previous.baseWritingDirection)
            seat(style, in: base, hanging: previous.headIndent - previous.firstLineHeadIndent)
            text.addAttribute(.paragraphStyle, value: style, range: part)
        }
    }
}
