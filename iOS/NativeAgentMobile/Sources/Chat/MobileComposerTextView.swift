import CoreGraphics
import Foundation
import SwiftUI
import UIKit
// Blueprint: | `MobileComposerTextView.swift` | UIKit text and focus bridging for the SwiftUI composer |

struct MobileComposerTextView: UIViewRepresentable {
    let text: String
    let placeholder: String
    let isFocused: Bool
    let maxLines: Int
    let enabled: Bool
    let onChange: (String) -> Void
    let onFocus: (Bool) -> Void
    let onSubmit: () -> Void

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MobileComposerTextView
        var measured: [CGFloat: CGFloat] = [:]
        var measuredFont: UIFont?
        var width: CGFloat = 0
        init(_ parent: MobileComposerTextView) { self.parent = parent }

        func measuredHeight(in textView: UITextView, width: CGFloat) -> CGFloat {
            if measuredFont != textView.font {
                measured.removeAll()
                measuredFont = textView.font
            }
            if let cached = measured[width] { return cached }
            let full = ceil(textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            measured[width] = full
            return full
        }

        func syncScrollMode(_ textView: UITextView) {
            let layoutWidth = textView.bounds.width
            guard layoutWidth > 44 else { return }
            let line = ceil(textView.font?.lineHeight ?? 22)
            let limit = line * CGFloat(parent.maxLines)
            let scrolls = measuredHeight(in: textView, width: layoutWidth) > limit
            if textView.isScrollEnabled != scrolls {
                textView.isScrollEnabled = scrolls
                if scrolls {
                    textView.scrollRangeToVisible(textView.selectedRange)
                }
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            measured.removeAll()
            syncScrollMode(textView)
            parent.onChange(textView.text)
            textView.invalidateIntrinsicContentSize()
        }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", textView.markedTextRange == nil else { return true }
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
        view.delegate = coordinator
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
            coordinator.syncScrollMode(view)
        }
        return view
    }

    func updateUIView(_ view: ComposerUITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text {
            view.text = text
            context.coordinator.measured.removeAll()
            view.invalidateIntrinsicContentSize()
        }
        context.coordinator.syncScrollMode(view)
        view.isEditable = enabled
        view.accessibilityLabel = placeholder
        guard isFocused != view.isFirstResponder else { return }
        let coordinator = context.coordinator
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
        let limit = line * CGFloat(maxLines)
        return CGSize(width: proposal.width.map { $0.isFinite ? $0 : width } ?? width, height: min(full, limit))
    }
}
