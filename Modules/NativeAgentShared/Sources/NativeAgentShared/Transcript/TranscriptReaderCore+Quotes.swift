import Foundation
import CoreGraphics
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Quotes.swift` | One count and copy button above each quoted passage in the viewport, outside the selectable words, taking only the finished block shown at that press |

final class TranscriptQuoteFragment: TranscriptFragment {
#if canImport(AppKit)
    private static let height: CGFloat = 26
#else
    private static let height: CGFloat = 44
#endif

    private var first: Bool { paragraphAttributes[TranscriptKey.topGap] != nil }
    override var topMargin: CGFloat { topGap + (first ? Self.height : 0) }

    var header: (id: String, frame: CGRect)? {
        guard first, let id = paragraphAttributes[TranscriptKey.blockID] as? String,
              let style = paragraphAttributes[.paragraphStyle] as? NSParagraphStyle else { return nil }
        let x = readsFromRight ? -style.tailIndent : style.firstLineHeadIndent
        let width = containerWidth - style.firstLineHeadIndent + style.tailIndent
        return (id, CGRect(x: x, y: layoutFragmentFrame.minY + topGap, width: max(0, width), height: Self.height))
    }
}

extension TranscriptReaderCore {
    public struct QuoteHeader {
        let frame: CGRect
        let fromRight: Bool
    }

    struct QuoteControl {
        let button: TranscriptPlatformView
        let source: String
    }

    public var quoteButtons: [TranscriptPlatformView] { quoteControls.values.map(\.button).sorted { $0.frame.minY < $1.frame.minY } }

    func clearQuotes() {
        for control in quoteControls.values { control.button.removeFromSuperview() }
        quoteControls.removeAll()
    }

    private func settledQuote(_ id: String) -> TranscriptBlock? {
        guard let at = index[id], !hiddenLive.contains(id) else { return nil }
        let block = shown.blocks[at]
        guard case .quote = block.kind, live?.messageID != block.messageID else { return nil }
        return block
    }

    public func placeQuotes(_ frames: [String: QuoteHeader], in view: TranscriptPlatformView, below top: TranscriptPlatformView? = nil) {
        for (id, control) in quoteControls where frames[id] == nil || settledQuote(id)?.source != control.source {
            quoteControls.removeValue(forKey: id)?.button.removeFromSuperview()
        }
        for (id, header) in frames {
            let button: TranscriptPlatformView
            if let control = quoteControls[id] {
                button = control.button
            } else {
                guard let block = settledQuote(id), let text = block.kind.quotedText else { continue }
                button = quoteButton(text.count)
                quoteControls[id] = QuoteControl(button: button, source: block.source)
#if canImport(AppKit)
                if let top, unsafe top.superview === view { view.addSubview(button, positioned: .below, relativeTo: top) }
                else { view.addSubview(button) }
#else
                view.addSubview(button)
#endif
            }
            var frame = header.frame
            frame.size.width = min(frame.width, ceil(button.intrinsicContentSize.width))
            if header.fromRight { frame.origin.x = header.frame.maxX - frame.width }
            if button.frame != frame { button.frame = frame }
        }
    }

    private func quoteButton(_ count: Int) -> TranscriptPlatformView {
        let label = "Copy · \(count) " + (count == 1 ? "character" : "characters")
#if canImport(AppKit)
        let button = NSButton(title: label, target: self, action: #selector(takeQuote(_:)))
        button.isBordered = false
        button.font = .systemFont(ofSize: TranscriptLook.Mac.labelSize, weight: .medium)
        button.contentTintColor = TranscriptLook.Mac.secondary
        button.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
#else
        var configuration = UIButton.Configuration.plain()
        configuration.title = label
        configuration.image = UIImage(systemName: "doc.on.doc")
        configuration.imagePadding = 6
        configuration.baseForegroundColor = .secondaryLabel
        configuration.buttonSize = .small
        let button = UIButton(configuration: configuration)
        button.addTarget(self, action: #selector(takeQuote(_:)), for: .touchUpInside)
#endif
        return button
    }

    @objc private func takeQuote(_ sender: TranscriptPlatformView) {
        guard let (id, control) = quoteControls.first(where: { $0.value.button === sender }),
              let block = settledQuote(id), block.source == control.source, let text = block.kind.quotedText else { return }
        copyQuote(text)
    }
}
