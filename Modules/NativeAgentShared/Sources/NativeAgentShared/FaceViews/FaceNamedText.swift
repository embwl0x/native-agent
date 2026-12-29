import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `FaceNamedText.swift` | A markdown document's named words (`[the spike](about:spike)`) in its TextKit view: the link taken off the text before links are sanitized and kept as an attribute of the face's own under a quiet dotted line, so it is never a web link; where each name stands, found once for each text, so a new name redraws only the words that lose or take the ground; and the text view that points at the words whose glyphs are under the pointer and holds them on a click or tap, everything else in it as it was |

enum FaceNamedWords: AttributedStringKey {
    typealias Value = String
    static let name = "NativeAgentFaceAbout"
    static let key = NSAttributedString.Key(name)

    static func kept(_ parsed: AttributedString) -> AttributedString {
        let found = parsed.runs.compactMap { run in run.link.flatMap(PartFace.About.name(of:)).map { (run.range, $0) } }
        guard !found.isEmpty else { return parsed }
        var kept = parsed
        for (range, name) in found {
            kept[range].link = nil
            kept[range][FaceNamedWords.self] = name
        }
        return kept
    }

    static func styled(_ name: String?, _ attributes: inout [NSAttributedString.Key: Any], line: Any) {
        guard let name else { return }
        attributes[key] = name
        attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
        attributes[.underlineColor] = line
    }

    static func places(in storage: NSTextStorage) -> [String: [NSRange]] {
        var places: [String: [NSRange]] = [:]
        unsafe storage.enumerateAttribute(key, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let name = value as? String { places[name, default: []].append(range) }
        }
        return places
    }

    static func ground(from old: String?, to new: String?, _ places: [String: [NSRange]], in storage: NSTextStorage, _ ground: Any) {
        let before = old.flatMap { places[$0] } ?? [], after = new.flatMap { places[$0] } ?? []
        guard !before.isEmpty || !after.isEmpty else { return }
        storage.beginEditing()
        for range in before { storage.removeAttribute(.backgroundColor, range: range) }
        for range in after { storage.addAttribute(.backgroundColor, value: ground, range: range) }
        storage.endEditing()
    }

    static func name(at point: CGPoint, near index: Int, in storage: NSTextStorage, _ layout: NSTextLayoutManager) -> String? {
        for index in [index, index - 1] where index >= 0 && index < storage.length {
            var range = NSRange()
            guard let name = unsafe storage.attribute(key, at: index, effectiveRange: &range) as? String, let content = layout.textContentManager,
                  let start = content.location(layout.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length), let words = NSTextRange(location: start, end: end) else { continue }
            var under = false
            layout.enumerateTextSegments(in: words, type: .standard, options: []) { _, frame, _, _ in
                under = frame.contains(point)
                return !under
            }
            if under { return name }
        }
        return nil
    }
}

#if os(macOS)
final class FaceNamedTextView: NSTextView {
    var attention: FaceAttention?
    private var pointed: String?
    private var places: [String: [NSRange]] = [:]
    private let source = UUID()

    private func name(_ event: NSEvent) -> String? {
        let point = convert(event.locationInWindow, from: nil)
        guard !places.isEmpty, bounds.contains(point), let textStorage = unsafe textStorage, let textLayoutManager else { return nil }
        let origin = textContainerOrigin
        return FaceNamedWords.name(at: CGPoint(x: point.x - origin.x, y: point.y - origin.y), near: characterIndexForInsertion(at: point),
                                   in: textStorage, textLayoutManager)
    }

    func took(_ words: NSAttributedString) {
        guard let textStorage = unsafe textStorage else { return }
        textStorage.setAttributedString(words)
        pointed = nil
        places = FaceNamedWords.places(in: textStorage)
    }

    func shows(_ name: String?) {
        guard pointed != name, let textStorage = unsafe textStorage else { return }
        FaceNamedWords.ground(from: pointed, to: name, places, in: textStorage, NSColor.labelColor.withAlphaComponent(0.12))
        pointed = name
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard let attention else { return }
        attention.point(name(event), by: source)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        attention?.point(nil, by: source)
    }

    override func mouseDown(with event: NSEvent) {
        let name = event.clickCount == 1 ? self.name(event) : nil
        super.mouseDown(with: event)
        guard let name, selectedRange().length == 0 else { return }
        attention?.hold(name)
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { attention?.point(nil, by: source) }
    }
}
#else
final class FaceNamedTextView: UITextView {
    var attention: FaceAttention?
    private var pointed: String?
    private var places: [String: [NSRange]] = [:]

    func took(_ words: NSAttributedString) {
        attributedText = words
        pointed = nil
        places = FaceNamedWords.places(in: textStorage)
    }

    func listens() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    func shows(_ name: String?) {
        guard pointed != name else { return }
        FaceNamedWords.ground(from: pointed, to: name, places, in: textStorage, UIColor.label.withAlphaComponent(0.12))
        pointed = name
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: self)
        guard tap.state == .ended, !places.isEmpty, let textLayoutManager, let near = closestPosition(to: point),
              let name = FaceNamedWords.name(at: CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top),
                                             near: offset(from: beginningOfDocument, to: near), in: textStorage, textLayoutManager) else { return }
        attention?.hold(name)
    }
}
#endif
