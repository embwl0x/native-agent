import SwiftUI
#if os(macOS)
import AppKit
import Combine
import CoreGraphics
import Foundation
#endif
// Blueprint: | `SelectableFaceRowText.swift` | macOS row text selection and copy |

#if os(macOS)
struct SelectableFaceRowText: View {
    let row: PartFace.Row
    let copyText: String
    let session: FacePageSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.faceStyle) private var style
    @State private var textScale = BoardGeometry.macTextScale

    var body: some View {
        InlineFaceText(title: row.title, value: row.value, tone: row.tone, ink: FaceTone.color(row.tone, inks: style.inks),
                       copyText: copyText, session: session, textScale: textScale)
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.AccessibilityDisplayOptionsDidChangeMessage.name)) { _ in
                textScale = BoardGeometry.macTextScale
            }
            .onChange(of: dynamicTypeSize, initial: true) { _, _ in textScale = BoardGeometry.macTextScale }
    }
}

private struct InlineFaceText: NSViewRepresentable {
    let title: String
    let value: String?
    let tone: PartFace.Tone?
    let ink: Color
    let copyText: String
    let session: FacePageSession
    let textScale: CGFloat

    func makeNSView(context: Context) -> ReadingView {
        let view = ReadingView(usingTextLayoutManager: false)
        view.session = session
        view.delegate = view
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        unsafe view.textContainer?.lineFragmentPadding = 0
        unsafe view.textContainer?.widthTracksTextView = true
        return view
    }

    func updateNSView(_ view: ReadingView, context: Context) {
        let words = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: (NSFont.systemFontSize * textScale).rounded(), weight: .medium),
            .foregroundColor: tone == .failed ? NSColor.systemRed : NSColor.secondaryLabelColor
        ])
        if let value, !value.isEmpty {
            words.append(NSAttributedString(string: "  " + value, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout, options: [:]).pointSize.rounded(),
                                                        weight: .regular),
                .foregroundColor: NSColor(ink)
            ]))
        }
        view.pending = (words, copyText)
        view.refresh()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReadingView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let rect = nsView.attributedString().boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: width, height: ceil(rect.height))
    }

    static func dismantleNSView(_ view: ReadingView, coordinator: ()) {
        view.clearFocus()
        view.session?.textSelections.remove(view.id)
        view.session?.copyMenus.remove(view.id)
        view.session = nil
    }

    final class ReadingView: NSTextView, NSTextViewDelegate, NSMenuDelegate {
        let id = UUID()
        weak var session: FacePageSession?
        var pending: (words: NSAttributedString, copyText: String)?
        private var copyText = ""

        func refresh() {
            guard selectedRange().length == 0, session?.copyMenus.contains(id) != true, let pending else { return }
            self.pending = nil
            copyText = pending.copyText
            if attributedString() != pending.words { unsafe textStorage?.setAttributedString(pending.words) }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            if selectedRange().length > 0 { session?.textSelections.insert(id) }
            else {
                session?.textSelections.remove(id)
                refresh()
            }
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            session?.focusedTextView = id
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            clearFocus()
            setSelectedRange(NSRange(location: 0, length: 0))
            session?.textSelections.remove(id)
            refresh()
            return true
        }

        func clearFocus() {
            if session?.focusedTextView == id { session?.focusedTextView = nil }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            let item = menu.addItem(withTitle: "Copy", action: #selector(copyFromMenu(_:)), keyEquivalent: "")
            item.target = self
            let range = selectedRange()
            item.representedObject = range.length > 0 ? attributedString().attributedSubstring(from: range).string : copyText
            return menu
        }

        func menuWillOpen(_ menu: NSMenu) { session?.copyMenus.insert(id) }
        func menuDidClose(_ menu: NSMenu) {
            session?.copyMenus.remove(id)
            refresh()
        }

        @objc private func copyFromMenu(_ item: NSMenuItem) {
            guard let words = item.representedObject as? String else { return }
            MacClipboard.copyForUser(words)
        }
    }
}
#endif
