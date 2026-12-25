import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptFragments.swift` | The Mac's user bubble (with its provenance line above and what became of it below) and code fragments; the shared delegate picks them |

extension TranscriptFragment {
    final func drawAppKit(at point: CGPoint, in context: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        body()
        context.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class TranscriptUserFragment: TranscriptFragment {
    private lazy var tag: (text: NSAttributedString, symbol: NSImage?)? = {
        guard beginsBubble, let label = paragraphAttributes[TranscriptKey.tagLabel] as? String else { return nil }
        let automated = (paragraphAttributes[TranscriptKey.tagAutomated] as? NSNumber)?.boolValue == true
        let color = automated ? TranscriptInk.trouble : TranscriptLook.Mac.secondary
        let font = ShellType.appKit(ShellType.captionSize, weight: .medium)
        let text = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: color])
        let symbol = (paragraphAttributes[TranscriptKey.tagSymbol] as? String)
            .flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color])))
        return (text, symbol)
    }()

    private lazy var note: NSAttributedString? = ((endsBubble ? paragraphAttributes[TranscriptKey.note] : nil) as? String).map {
        NSAttributedString(string: $0, attributes: [.font: ShellType.appKit(ShellType.captionSize, weight: .medium),
                                                    .foregroundColor: TranscriptLook.Mac.secondary])
    }

    override var topMargin: CGFloat { beginsBubble ? topGap + (tag == nil ? 0 : TranscriptLook.provenanceHeight) + TranscriptMetrics.bubblePadV : 0 }
    override var bottomMargin: CGFloat { endsBubble ? TranscriptMetrics.bubblePadV + (note == nil ? 0 : TranscriptLook.provenanceHeight) : 0 }

    private var bubbleRect: CGRect { bubble(horizontal: TranscriptMetrics.bubblePadH, vertical: TranscriptMetrics.bubblePadV) }

    private var tagRect: CGRect {
        guard let tag, bubbleRect != .zero else { return .zero }
        let size = tag.text.size()
        let symbolWidth = tag.symbol.map { $0.size.width + 4 } ?? 0
        let width = ceil(size.width + symbolWidth)
        return CGRect(x: bubbleLabelX(bubbleRect, width: width), y: bubbleRect.minY - TranscriptLook.provenanceHeight, width: width, height: ceil(size.height))
    }

    private var noteRect: CGRect {
        guard let note, bubbleRect != .zero else { return .zero }
        let size = note.size()
        return CGRect(x: bubbleLabelX(bubbleRect, width: ceil(size.width)), y: bubbleRect.maxY + 2, width: ceil(size.width), height: ceil(size.height))
    }

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(bubbleRect.insetBy(dx: -1, dy: -1)).union(tagRect).union(noteRect)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        let corners = TranscriptMetrics.userCorners
        fillBubble(bubbleRect, color: TranscriptInk.userBubble, stroke: TranscriptInk.contrastRim, at: point, in: context) {
            TranscriptShapes.rounded($0, topLeft: beginsBubble ? corners.topLeading : 0, topRight: beginsBubble ? corners.topTrailing : 0,
                                     bottomRight: endsBubble ? corners.bottomTrailing : 0, bottomLeft: endsBubble ? corners.bottomLeading : 0)
        }
        if let tag {
            let rect = tagRect
            drawAppKit(at: point, in: context) {
                var x = rect.minX
                if let symbol = tag.symbol {
                    let side = symbol.size
                    symbol.draw(in: CGRect(x: x, y: rect.midY - side.height / 2, width: side.width, height: side.height),
                                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    x += side.width + 4
                }
                tag.text.draw(at: CGPoint(x: x, y: rect.minY))
            }
        }
        if let note {
            let rect = noteRect
            drawAppKit(at: point, in: context) { note.draw(at: rect.origin) }
        }
        super.draw(at: point, in: context)
    }
}

final class TranscriptCodeFragment: TranscriptFragment {
    var headerHeight: CGFloat { max(TranscriptLook.codeHeaderHeight, ceil(language?.size().height ?? 0) + 8) }
    override var topMargin: CGFloat { topGap + headerHeight + TranscriptMetrics.codePadV }
    override var bottomMargin: CGFloat { TranscriptMetrics.codePadV }

    private lazy var language: NSAttributedString? = (paragraphAttributes[TranscriptKey.language] as? String).map {
        let font = (paragraphAttributes[TranscriptKey.languageFontSize] as? NSNumber)
            .map { NSFont.systemFont(ofSize: CGFloat($0.doubleValue), weight: .medium) }
            ?? ShellType.appKit(ShellType.captionSize, weight: .medium)
        return NSAttributedString(string: $0, attributes: [
            .font: font,
            .foregroundColor: TranscriptLook.Mac.secondary,
        ])
    }

    var insetRect: CGRect {
        guard let start = textStartX else { return .zero }
        let left = start - TranscriptMetrics.codePadH
        let right = containerWidth - TranscriptMetrics.gutter - layoutFragmentFrame.minX
        return CGRect(x: left, y: topGap, width: max(0, right - left), height: max(0, layoutFragmentFrame.height - topGap))
    }

    override var renderingSurfaceBounds: CGRect { super.renderingSurfaceBounds.union(insetRect.insetBy(dx: -1, dy: -1)) }

    override func draw(at point: CGPoint, in context: CGContext) {
        let inset = insetRect
        fillBackground(inset, color: TranscriptInk.codeFill, stroke: TranscriptInk.rim, at: point, in: context) {
            TranscriptShapes.rounded($0, radius: TranscriptMetrics.codeRadius)
        }
        if inset != .zero {
            let divider = inset.minY + headerHeight
            context.saveGState()
            context.translateBy(x: point.x, y: point.y)
            context.setFillColor(TranscriptInk.hairline.withAlphaComponent(0.4).cgColor)
            context.fill(CGRect(x: inset.minX, y: divider, width: inset.width, height: 0.5))
            context.restoreGState()
            if let language {
                let size = language.size()
                drawAppKit(at: point, in: context) {
                    language.draw(at: CGPoint(x: inset.minX + TranscriptMetrics.codePadH,
                                              y: inset.minY + (headerHeight - size.height) / 2))
                }
            }
        }
        super.draw(at: point, in: context)
    }
}
