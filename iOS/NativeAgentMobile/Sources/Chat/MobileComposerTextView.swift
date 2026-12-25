import CoreGraphics
import Foundation
import SwiftUI
import UIKit
// Blueprint: | `MobileComposerTextView.swift` | UIKit text and focus for the composer, with the starting draft and selection carried through a delayed paste |

struct MobileComposerTextView: UIViewRepresentable {
    let box: ChatBox
    let draft: MobileChatDraft
    let timesPut: Int
    let placeholder: String
    let isFocused: Bool
    let maxLines: Int
    let enabled: Bool
    let onFocus: (Bool) -> Void
    let onSubmit: () -> Void

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UITextPasteDelegate {
        var parent: MobileComposerTextView
        var replacing = false
        private var pasting = false
        var measured: [CGFloat: CGFloat] = [:]
        var width: CGFloat = 0
        var shown: CGFloat = 0
        init(_ parent: MobileComposerTextView) { self.parent = parent }

        private static let pasteKey = NSAttributedString.Key("NativeAgent.draft")
        private struct Paste {
            let target: ChatBox.Destination
            let selection: NSRange
        }

        func textPasteConfigurationSupporting(_ input: any UITextPasteConfigurationSupporting, transform item: any UITextPasteItem) {
            guard let view = input as? UITextView, let target = parent.box.destination(), target.draft === parent.draft else {
                item.setNoResult()
                return
            }
            let paste = Paste(target: target, selection: view.selectedRange)
            Task {
                let words: String? = await withCheckedContinuation { continuation in
                    _ = item.itemProvider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
                }
                guard let words else {
                    item.setNoResult()
                    parent.box.store.errorBanner = "I couldn’t read the pasted text."
                    return
                }
                item.setResult(attributedString: NSAttributedString(string: words, attributes: [Self.pasteKey: paste]))
            }
        }

        func textPasteConfigurationSupporting(_ input: any UITextPasteConfigurationSupporting,
                                              performPasteOf text: NSAttributedString, to range: UITextRange) -> UITextRange {
            guard text.length > 0, let paste = text.attribute(Self.pasteKey, at: 0, effectiveRange: nil) as? Paste else { return range }
            let box = parent.box
            if let view = input as? UITextView, box.stillShowing(paste.target), parent.draft === paste.target.draft {
                pasting = true
                defer { pasting = false }
                view.replace(range, withText: text.string)
                textViewDidChange(view)
                return view.selectedTextRange ?? range
            }
            box.edit(paste.target) { kept in
                let length = kept.text.utf16.count
                let start = min(paste.selection.location, length)
                let count = min(paste.selection.length, length - start)
                guard let selection = Range(NSRange(location: start, length: count), in: kept.text) else {
                    box.store.errorBanner = "I couldn’t paste there because the text changed."
                    return
                }
                kept.text.replaceSubrange(selection, with: text.string)
            }
            return range
        }

        func limit(in textView: UITextView) -> CGFloat {
            ceil(textView.font?.lineHeight ?? 22) * CGFloat(parent.maxLines)
        }

        func measuredHeight(in textView: ComposerUITextView, width: CGFloat) -> CGFloat {
            if textView.measuredFont != textView.font {
                measured.removeAll()
                textView.measuredFont = textView.font
            }
            if let cached = measured[width] { return cached }
            let full = ceil(textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            measured[width] = full
            return full
        }

        func syncHeight(_ textView: ComposerUITextView) {
            let layoutWidth = textView.bounds.width
            guard layoutWidth > 44 else { return }
            let full = measuredHeight(in: textView, width: layoutWidth), most = limit(in: textView)
            let scrolls = full > most
            if textView.isScrollEnabled != scrolls {
                textView.isScrollEnabled = scrolls
                if scrolls {
                    textView.scrollRangeToVisible(textView.selectedRange)
                }
            }
            if min(full, most) != shown { textView.heightChanged() }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let textView = textView as? ComposerUITextView, !replacing,
                  parent.timesPut == parent.draft.timesPut else { return }
            measured.removeAll()
            parent.draft.typed(textView.text)
            syncHeight(textView)
        }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard !pasting, text == "\n", textView.markedTextRange == nil else { return true }
            guard !replacing, parent.timesPut == parent.draft.timesPut else { return false }
            parent.onSubmit()
            return false
        }
        func textViewDidBeginEditing(_ textView: UITextView) { parent.onFocus(true) }
        func textViewDidEndEditing(_ textView: UITextView) { parent.onFocus(false) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ComposerUITextView {
        let view = ComposerUITextView()
        let coordinator = context.coordinator
        view.textAlignment = .natural
        view.text = draft.text
        view.delegate = coordinator
        view.pasteDelegate = coordinator
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.tintColor = .label
        view.returnKeyType = .send
        view.isScrollEnabled = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.onLayoutWidth = { [weak coordinator, weak view] _ in
            guard let coordinator, let view else { return }
            coordinator.syncHeight(view)
        }
        return view
    }

    func updateUIView(_ view: ComposerUITextView, context: Context) {
        let coordinator = context.coordinator
        guard timesPut == draft.timesPut else { return }
        if coordinator.parent.draft !== draft || coordinator.parent.timesPut != timesPut {
            coordinator.replacing = true
            if view.markedTextRange != nil { view.unmarkText() }
            view.text = draft.text
            coordinator.measured.removeAll()
            coordinator.replacing = false
        }
        coordinator.parent = self
        coordinator.syncHeight(view)
        if view.isEditable != enabled { view.isEditable = enabled }
        view.accessibilityLabel = placeholder
        guard isFocused != view.isFirstResponder else { return }
        Task { @MainActor [weak view] in
            guard let view, coordinator.parent.isFocused != view.isFirstResponder else { return }
            if coordinator.parent.isFocused { view.becomeFirstResponder() } else { view.resignFirstResponder() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: ComposerUITextView, context: Context) -> CGSize? {
        let coordinator = context.coordinator
        let line = ceil(view.font?.lineHeight ?? 22)
        var width = proposal.width ?? coordinator.width
        if !width.isFinite { width = coordinator.width }
        guard width > 44 else { return CGSize(width: proposal.width ?? 44, height: line) }
        coordinator.width = width
        let full = coordinator.measuredHeight(in: view, width: width)
        coordinator.shown = min(full, coordinator.limit(in: view))
        return CGSize(width: proposal.width.map { $0.isFinite ? $0 : width } ?? width, height: coordinator.shown)
    }
}
