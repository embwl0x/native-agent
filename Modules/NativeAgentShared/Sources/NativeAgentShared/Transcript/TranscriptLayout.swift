import CoreGraphics
import Foundation
#if canImport(AppKit)
import AppKit
public typealias TranscriptColor = NSColor
public typealias TranscriptFont = NSFont
#else
import UIKit
public typealias TranscriptColor = UIColor
public typealias TranscriptFont = UIFont
#endif

// Blueprint: | `TranscriptLayout.swift` | `TranscriptParagraph`, `TranscriptFragment`, `TranscriptFoldFragment`, `TranscriptLayoutDelegate`, `TranscriptAttachment`, `TranscriptShapes`: paragraph kinds and gaps, fragment and bubble geometry, inline code's ground, the fold chevron in its headline's ink, fold hiding, an attachment with nothing left hidden with its gap, attachment room and decoration shapes for Mac and phone |

public enum TranscriptParagraph: String {
    case user, reply, heading, quote, listItem, code, foldHeadline, foldDetail, gap, hand, change, attachment

    public init(_ kind: TranscriptBlock.Kind) {
        switch kind {
        case .user: self = .user
        case .reply: self = .reply
        case .heading: self = .heading
        case .quote: self = .quote
        case .listItem: self = .listItem
        case .code: self = .code
        case .foldHeadline: self = .foldHeadline
        case .foldDetail: self = .foldDetail
        case .gap: self = .gap
        case .hand: self = .hand
        case .change: self = .change
        case .attachment: self = .attachment
        }
    }

    public static func of(_ paragraph: NSTextParagraph) -> TranscriptParagraph? {
        let text = paragraph.attributedString
        guard text.length > 0, let raw = unsafe text.attribute(TranscriptKey.kind, at: 0, effectiveRange: nil) as? String else { return nil }
        return TranscriptParagraph(rawValue: raw)
    }
}

open class TranscriptFragment: NSTextLayoutFragment {
    public final lazy var paragraphAttributes: [NSAttributedString.Key: Any] = {
        guard let paragraph = self.textElement as? NSTextParagraph, paragraph.attributedString.length > 0 else { return [:] }
        return unsafe paragraph.attributedString.attributes(at: 0, effectiveRange: nil)
    }()
    public final lazy var topGap: CGFloat = (self.paragraphAttributes[TranscriptKey.topGap] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    public final var cachedPath: CGPath?
    public final var cachedRect = CGRect.null

    open override var topMargin: CGFloat { topGap }

    private final lazy var edges = (self.paragraphAttributes[TranscriptKey.bubbleEdges] as? NSNumber)?.intValue ?? 3
    public final var beginsBubble: Bool { edges & 1 != 0 }
    public final var endsBubble: Bool { edges & 2 != 0 }

    final var readsFromRight: Bool {
        (paragraphAttributes[.paragraphStyle] as? NSParagraphStyle)?.baseWritingDirection == .rightToLeft
    }

    public final func bubbleLabelX(_ rect: CGRect, width: CGFloat) -> CGFloat {
        TranscriptDirection.rightToLeft ? rect.minX : rect.maxX - width
    }

    public final func bubble(horizontal: CGFloat, vertical: CGFloat) -> CGRect {
        guard let style = paragraphAttributes[.paragraphStyle] as? NSParagraphStyle,
              let first = textLineFragments.first, let last = textLineFragments.last else { return .zero }
        let left = readsFromRight ? -style.tailIndent : style.firstLineHeadIndent
        let width = containerWidth - style.firstLineHeadIndent + style.tailIndent
        let top = beginsBubble ? first.typographicBounds.minY - vertical : 0
        let bottom = endsBubble ? last.typographicBounds.maxY + vertical : layoutFragmentFrame.height
        return CGRect(x: left - layoutFragmentFrame.minX - horizontal, y: top,
                      width: width + 2 * horizontal, height: bottom - top)
    }

    public final func fillBubble(_ rect: CGRect, color: TranscriptColor, stroke: TranscriptColor?, at point: CGPoint,
                                 in context: CGContext, shape: (CGRect) -> CGPath) {
        context.saveGState()
        let above: CGFloat = beginsBubble ? 1 : 0
        let below: CGFloat = endsBubble ? 1 : 0
        context.clip(to: CGRect(x: point.x + rect.minX - 1, y: point.y + rect.minY - above,
                                width: rect.width + 2, height: rect.height + above + below))
        fillBackground(rect, color: color, stroke: stroke, at: point, in: context, shape: shape)
        context.restoreGState()
    }

    public final var textStartX: CGFloat? {
        guard let line = textLineFragments.first else { return nil }
        return line.typographicBounds.minX + line.locationForCharacter(at: line.characterRange.lowerBound).x
    }

    public final var containerWidth: CGFloat {
        textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
    }

    private final lazy var codeFont: TranscriptFont? = {
        guard self.paragraphAttributes[TranscriptKey.kind] as? String != TranscriptParagraph.code.rawValue,
              let paragraph = self.textElement as? NSTextParagraph else { return nil }
        let text = paragraph.attributedString
        var largest: TranscriptFont?
        unsafe text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let font = value as? TranscriptFont, transcriptMonospaced(font), font.pointSize > largest?.pointSize ?? 0 { largest = font }
        }
        return largest
    }()

    private final var inlineCodeGrounds: [(rect: CGRect, ink: TranscriptColor)] {
        guard codeFont != nil, let paragraph = textElement as? NSTextParagraph, let start = paragraph.elementRange?.location,
              let layout = textLayoutManager, let content = layout.textContentManager else { return [] }
        let text = paragraph.attributedString
        let string = text.string as NSString
        let user = paragraphAttributes[TranscriptKey.kind] as? String == TranscriptParagraph.user.rawValue
        let left = layoutFragmentFrame.minX
        var grounds: [(rect: CGRect, ink: TranscriptColor)] = []
        unsafe text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, run, _ in
            guard let font = value as? TranscriptFont, transcriptMonospaced(font),
                  let ink = unsafe text.attribute(.foregroundColor, at: run.location, effectiveRange: nil) as? TranscriptColor else { return }
            let pad = (font.pointSize * 0.2).rounded()
            let block = user && transcriptStandsAlone(run, in: string)
            var whole = CGRect.null
            for line in textLineFragments {
                let range = NSIntersectionRange(line.characterRange, run)
                var end = NSMaxRange(range)
                while end > range.location, let scalar = UnicodeScalar(string.character(at: end - 1)),
                      CharacterSet.whitespacesAndNewlines.contains(scalar) { end -= 1 }
                guard range.length > 0, end > range.location, let from = content.location(start, offsetBy: range.location),
                      let to = content.location(start, offsetBy: end), let piece = NSTextRange(location: from, end: to) else { continue }
                let baseline = line.typographicBounds.minY + line.glyphOrigin.y
                layout.enumerateTextSegments(in: piece, type: .standard, options: .rangeNotRequired) { _, segment, _, _ in
                    let rect = CGRect(x: segment.minX - left - pad, y: baseline - font.ascender, width: segment.width + 2 * pad,
                                      height: font.ascender - font.descender)
                    if block { whole = whole.union(rect) } else { grounds.append((rect: rect, ink: ink)) }
                    return true
                }
            }
            if !whole.isNull { grounds.append((rect: whole, ink: ink)) }
        }
        return grounds
    }

    open override var renderingSurfaceBounds: CGRect {
        guard let font = codeFont else { return super.renderingSurfaceBounds }
        let pad = (font.pointSize * 0.2).rounded()
        return textLineFragments.reduce(super.renderingSurfaceBounds) { bounds, line in
            let baseline = line.typographicBounds.minY + line.glyphOrigin.y
            let band = CGRect(x: line.typographicBounds.minX - pad, y: baseline - font.ascender,
                              width: line.typographicBounds.width + 2 * pad, height: font.ascender - font.descender)
            return bounds.union(band).union(line.typographicBounds.insetBy(dx: -pad, dy: 0))
        }
    }

    open override func draw(at point: CGPoint, in context: CGContext) {
        let grounds = inlineCodeGrounds
        if !grounds.isEmpty {
            context.saveGState()
            context.translateBy(x: point.x, y: point.y)
            for ground in grounds {
                let ink = ground.ink.cgColor
                guard let fill = ink.copy(alpha: ink.alpha * 0.1) else { continue }
                context.addPath(TranscriptShapes.rounded(ground.rect, radius: NativeAgentRadius.control))
                context.setFillColor(fill)
                context.fillPath()
            }
            context.restoreGState()
        }
        super.draw(at: point, in: context)
    }
}

private func transcriptStandsAlone(_ run: NSRange, in string: NSString) -> Bool {
    let breaks = CharacterSet.newlines
    let isBreak = { (index: Int) in UnicodeScalar(string.character(at: index)).map { breaks.contains($0) } ?? false }
    var end = NSMaxRange(run)
    while end > run.location, isBreak(end - 1) || string.character(at: end - 1) == 0x20 { end -= 1 }
    if (run.location..<end).contains(where: isBreak) { return true }
    return (run.location == 0 || isBreak(run.location - 1)) && (NSMaxRange(run) >= string.length || isBreak(NSMaxRange(run)))
}

private func transcriptMonospaced(_ font: TranscriptFont) -> Bool {
#if canImport(AppKit)
    font.isFixedPitch
#else
    font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
#endif
}

extension TranscriptBlock.Lead {
    public func topGap(message: CGFloat) -> CGFloat {
        switch self {
        case .none: 0
        case .message: message
        case .paragraph: StreamingParagraphText.paragraphGap
        case .listItem: NativeAgentSpacing.xs
        case .detail: NativeAgentSpacing.xs
        case .gap: message + NativeAgentSpacing.sm
        }
    }
}

extension TranscriptFragment {
    public final func fillBackground(_ rect: CGRect, color: TranscriptColor, stroke: TranscriptColor? = nil, at point: CGPoint,
                                     in context: CGContext, shape: (CGRect) -> CGPath) {
        guard rect.width > 0, rect.height > 0 else { return }
        if cachedPath == nil || cachedRect != rect {
            cachedPath = shape(rect)
            cachedRect = rect
        }
        guard let path = cachedPath else { return }
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        context.addPath(path)
        context.setFillColor(color.cgColor)
        context.fillPath()
        if let stroke {
            context.addPath(path)
            context.setStrokeColor(stroke.cgColor)
            context.setLineWidth(0.8)
            context.strokePath()
        }
        context.restoreGState()
    }
}

public final class TranscriptFoldFragment: TranscriptFragment {
    public var isOpen = false

    private var chevronRect: CGRect {
        guard let line = textLineFragments.first, let style = paragraphAttributes[.paragraphStyle] as? NSParagraphStyle,
              let font = paragraphAttributes[.font] as? TranscriptFont else { return .zero }
        let inset = style.firstLineHeadIndent
        let side = min((font.capHeight * 0.85).rounded(), (inset / 1.75).rounded(.down))
        guard side > 0 else { return .zero }
        let middle = line.typographicBounds.minY + line.glyphOrigin.y - font.capHeight / 2
        let x = readsFromRight ? containerWidth - inset + side * 0.75 : inset - side * 1.75
        return CGRect(x: x - layoutFragmentFrame.minX, y: middle - side / 2, width: side, height: side)
    }

    private var chevron: CGPath {
        let rect = chevronRect
        let inset = rect.width / 4, tip = rect.width / 8
        let path = CGMutablePath()
        if isOpen {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + inset))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - tip))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + inset))
        } else {
            let back = readsFromRight ? rect.maxX - inset : rect.minX + inset
            path.move(to: CGPoint(x: back, y: rect.minY))
            path.addLine(to: CGPoint(x: readsFromRight ? rect.minX + tip : rect.maxX - tip, y: rect.midY))
            path.addLine(to: CGPoint(x: back, y: rect.maxY))
        }
        return path
    }

    public override var renderingSurfaceBounds: CGRect { super.renderingSurfaceBounds.union(chevronRect.insetBy(dx: -2, dy: -2)) }

    public override func draw(at point: CGPoint, in context: CGContext) {
        let rect = chevronRect
        if rect != .zero, let ink = paragraphAttributes[.foregroundColor] as? TranscriptColor {
            context.saveGState()
            context.translateBy(x: point.x, y: point.y)
            context.addPath(chevron)
            context.setStrokeColor(ink.cgColor)
            context.setLineWidth(rect.width * 3 / 16)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
            context.restoreGState()
        }
        super.draw(at: point, in: context)
    }
}

public final class TranscriptLayoutDelegate: NSObject, NSTextContentStorageDelegate, NSTextLayoutManagerDelegate {
    public typealias Make = (NSTextElement, NSTextRange?) -> NSTextLayoutFragment

    var needsPlacement = true
    var needsSight = true
    func changed() {
        needsPlacement = true
        needsSight = true
    }

    public var openFolds: Set<String> = []
    public var vacant: Set<String> = []
    var edgeRoom: [String: CGFloat] = [:]
    private let user: Make
    private let code: Make

    public init(user: @escaping Make, code: @escaping Make) {
        self.user = user
        self.code = code
        super.init()
    }

    public func textContentManager(_ textContentManager: NSTextContentManager, shouldEnumerate textElement: NSTextElement,
                                   options: NSTextContentManager.EnumerationOptions) -> Bool {
        guard let storage = textContentManager as? NSTextContentStorage, let text = storage.textStorage,
              let start = textElement.elementRange?.location else { return true }
        let offset = storage.offset(from: storage.documentRange.location, to: start)
        guard offset >= 0, offset < text.length else { return true }
        if unsafe text.attribute(TranscriptKey.liveHidden, at: offset, effectiveRange: nil) as? Bool == true { return false }
        if !vacant.isEmpty, let id = unsafe text.attribute(TranscriptKey.blockID, at: offset, effectiveRange: nil) as? String, vacant.contains(id) { return false }
        guard let group = unsafe text.attribute(TranscriptKey.foldGroup, at: offset, effectiveRange: nil) as? String else { return true }
        return openFolds.contains(group)
    }

    public func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                                  in textElement: NSTextElement) -> NSTextLayoutFragment {
        changed()
        let made = fragment(textElement)
        if !vacant.isEmpty, let fragment = made as? TranscriptFragment, let start = textElement.elementRange?.location,
           let storage = textLayoutManager.textContentManager as? NSTextContentStorage {
            fragment.topGap = max(fragment.topGap, vacantGap(before: start, in: storage))
        }
        return made
    }

    private func vacantGap(before start: any NSTextLocation, in storage: NSTextContentStorage) -> CGFloat {
        guard let text = storage.textStorage else { return 0 }
        var gap: CGFloat = 0
        var end = min(storage.offset(from: storage.documentRange.location, to: start), text.length)
        while end > 0 {
            let above = text.mutableString.paragraphRange(for: NSRange(location: end - 1, length: 0)).location
            let attributes = unsafe text.attributes(at: above, effectiveRange: nil)
            guard let id = attributes[TranscriptKey.blockID] as? String, vacant.contains(id) else { break }
            gap = max(gap, (attributes[TranscriptKey.topGap] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0)
            end = above
        }
        return gap
    }

    private func fragment(_ textElement: NSTextElement) -> NSTextLayoutFragment {
        let range = textElement.elementRange
        guard let paragraph = textElement as? NSTextParagraph, let kind = TranscriptParagraph.of(paragraph) else {
            return TranscriptFragment(textElement: textElement, range: range)
        }
        switch kind {
        case .user:
            return user(textElement, range)
        case .code:
            return code(textElement, range)
        case .foldHeadline:
            let fragment = TranscriptFoldFragment(textElement: textElement, range: range)
            if let group = unsafe paragraph.attributedString.attribute(TranscriptKey.foldOpens, at: 0, effectiveRange: nil) as? String {
                fragment.isOpen = openFolds.contains(group)
            }
            return fragment
        case .quote:
            return TranscriptQuoteFragment(textElement: textElement, range: range)
        case .reply where !edgeRoom.isEmpty:
            let fragment = AnswerEdgeFragment(textElement: textElement, range: range)
            if let id = fragment.paragraphAttributes[TranscriptKey.blockID] as? String { fragment.room = edgeRoom[id] ?? 0 }
            return fragment
        case .reply, .heading, .listItem, .foldDetail, .gap, .hand, .change, .attachment:
            return TranscriptFragment(textElement: textElement, range: range)
        }
    }
}

public final class TranscriptAttachment: NSTextAttachment {
    public let blockID: String

    public init(blockID: String) {
        self.blockID = blockID
#if canImport(AppKit)
        super.init(data: Data(blockID.utf8), ofType: "com.nativeagent.transcript.attachment")
#else
        super.init(data: nil, ofType: nil)
#endif
        allowsTextAttachmentView = false
    }

    public required init?(coder: NSCoder) { nil }

#if canImport(AppKit)
    public override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                               textContainer: NSTextContainer?) -> NSImage? { nil }
#else
    public override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                               textContainer: NSTextContainer?) -> UIImage? { UIImage() }
#endif

    public override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                          textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        CGRect(x: 0, y: 0, width: min(bounds.width, proposedLineFragment.width), height: bounds.height)
    }
}

public enum TranscriptShapes {
    public static func rounded(_ rect: CGRect, topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) -> CGPath {
        let limit = min(rect.width, rect.height) / 2
        let tl = min(topLeft, limit), tr = min(topRight, limit), br = min(bottomRight, limit), bl = min(bottomLeft, limit)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY + tr), radius: tr)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX - br, y: rect.maxY), radius: br)
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bl), radius: bl)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX + tl, y: rect.minY), radius: tl)
        path.closeSubpath()
        return path
    }

    public static func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
        rounded(rect, topLeft: radius, topRight: radius, bottomRight: radius, bottomLeft: radius)
    }
}
