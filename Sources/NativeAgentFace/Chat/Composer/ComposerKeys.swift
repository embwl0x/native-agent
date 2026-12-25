import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `ComposerKeys.swift` | `ComposerKeys`, `ComposerEditor`: the text editor behind the focused composer: Tab, slash, Shift-Return and attachment paste, undo that stays with the conversation it was typed in, the range each edit touched reported to the draft while it holds spoken words, the selection speech replaces and Discard gives back, its suggestions closed when Escape comes to it (`FaceEscapeUser`), Page Up and Page Down turned to the transcript of its window and Up in an empty field to the newest words the user sent there (`reads`), the keys typed over the transcript of its window, the first one and dead ones too, once the caret has come to it (`come`), a waiting draft never left selected whole when the caret comes to it (`keepWords`), a question the field was offered selected whole once its window has the keys (`takeOffer`), word to the draft when a character being composed is done, and the words still being heard drawn quiet |

struct ComposerKeys: NSViewRepresentable {
    let draft: ChatComposerDraft
    var active: Bool
    var breaksLines = true
    var move: (Bool) -> Bool
    var suggestionKey: ((UInt16) -> Bool)? = nil
    var onPaste: (([NSItemProvider]) -> Void)? = nil
    var focus: (() -> Void)? = nil

    func makeNSView(context: Context) -> ComposerEditor { ComposerEditor() }
    func updateNSView(_ view: ComposerEditor, context: Context) {
        view.focus = focus
        view.take(draft, active: active)
        view.breaksLines = breaksLines
        view.move = move
        view.suggestionKey = suggestionKey
        view.onPaste = onPaste
    }

    static func dismantleNSView(_ view: ComposerEditor, coordinator: ()) { view.stop() }
}

final class ComposerEditor: NSView, FaceEscapeUser {
    var move: ((Bool) -> Bool)?
    var breaksLines = true
    func closesList() -> Bool { editor != nil && suggestionKey?(53) == true }
    var suggestionKey: ((UInt16) -> Bool)?
    var onPaste: (([NSItemProvider]) -> Void)?
    var focus: (() -> Void)?
    var isTypedIn: Bool { editor != nil }
    private static let mounted = NSHashTable<ComposerEditor>.weakObjects()
    private var coming: [NSEvent]?
    private var arrival: NSKeyValueObservation?
    private var active = false
    private weak var draft: ChatComposerDraft?
    private var conversation: String?
    private var monitor: Any?
    private weak var watched: NSTextStorage?
    private var owedSelection: Range<Int>?

    private var editor: NSTextView? {
        guard active, let text = window?.firstResponder as? NSTextView, text.isEditable else { return nil }
        return text
    }
    var isComposing: Bool { editor?.hasMarkedText() == true }
    var selection: Range<Int>? {
        if let owedSelection { return owedSelection }
        guard let editor, editor.string == draft?.text else { return nil }
        return Range(editor.selectedRange())
    }

    func take(_ next: ChatComposerDraft, active: Bool) {
        if let conversation, conversation != next.sessionId {
            let editor = window?.firstResponder as? NSTextView
            editor?.breakUndoCoalescing()
            editor?.undoManager?.removeAllActions()
            window?.undoManager?.removeAllActions()
        }
        conversation = next.sessionId
        if draft !== next || !active { owedSelection = nil }
        if draft !== next, draft?.editor === self { draft?.editor = nil }
        draft = next
        let arrived = active && !self.active
        self.active = active
        if active {
            next.editor = self
            DispatchQueue.main.async { [weak self] in
                self?.land()
                if arrived { self?.keepWords() }
                self?.watch()
                self?.takeOffer()
                self?.applySelection()
            }
        } else if next.editor === self { next.editor = nil }
    }

    static func standing(in window: NSWindow?, for session: String) -> ComposerEditor? {
        guard let window else { return nil }
        return mounted.allObjects.first {
            $0.window === window && $0.conversation == session && $0.focus != nil && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    func come(with key: NSEvent? = nil) {
        if coming == nil, let editor {
            if let key { editor.keyDown(with: key) }
            return
        }
        coming = (coming ?? []) + [key].compactMap(\.self)
        if arrival == nil {
            arrival = window?.observe(\.firstResponder) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.land() }
            }
        }
        focus?()
    }

    private func land() {
        guard let keys = coming, let editor else { return }
        coming = nil
        arrival = nil
        watch()
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        for key in keys { editor.keyDown(with: key) }
    }

    private func keepWords() {
        guard let editor, !editor.hasMarkedText() else { return }
        let end = (editor.string as NSString).length
        if end > 0, editor.selectedRange() == NSRange(location: 0, length: end) { editor.setSelectedRange(NSRange(location: end, length: 0)) }
    }

    func takeOffer() {
        guard let editor, window?.isKeyWindow == true, let draft, editor.string == draft.text, draft.takesOffer() else { return }
        editor.selectAll(nil)
    }

    @objc private func cameForward(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in self?.takeOffer() }
    }

    func keepSelection(through change: EditedRange, after words: Int, replacing target: Range<Int>?, restoring: Bool) {
        guard let now = selection else { return }
        let low = change.range.lowerBound, high = change.range.upperBound, shift = change.count - change.range.count
        if let target, now == target || (restoring && now.isEmpty && now.lowerBound == target.upperBound) {
            owedSelection = (restoring ? target.lowerBound : words)..<words
        } else if now.isEmpty {
            let caret = now.lowerBound < low ? now.lowerBound : now.lowerBound > high ? now.lowerBound + shift : words
            owedSelection = caret..<caret
        } else {
            let from = now.lowerBound >= high ? now.lowerBound + shift : min(now.lowerBound, low)
            let to = now.upperBound <= low ? now.upperBound : now.upperBound >= high ? now.upperBound + shift : words
            owedSelection = from..<max(from, to)
        }
    }

    func applySelection() {
        guard let owedSelection, let editor, !editor.hasMarkedText(), editor.string == draft?.text else { return }
        self.owedSelection = nil
        editor.setSelectedRange(NSRange(owedSelection.clamped(to: 0..<(editor.textStorage?.length ?? 0))))
    }

    func drawHeard() {
        guard let editor, let storage = editor.textStorage else { return }
        let heard = draft?.heardRange.flatMap { $0.upperBound <= storage.length ? NSRange($0) : nil }
        if let layout = editor.textLayoutManager {
            layout.removeRenderingAttribute(.foregroundColor, for: layout.documentRange)
            guard let heard, let content = layout.textContentManager,
                  let start = content.location(layout.documentRange.location, offsetBy: heard.location),
                  let end = content.location(start, offsetBy: heard.length),
                  let range = NSTextRange(location: start, end: end) else { return }
            layout.addRenderingAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, for: range)
        } else if let layout = editor.layoutManager {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
            if let heard { layout.addTemporaryAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, forCharacterRange: heard) }
        }
    }

    private func watch() {
        guard let storage = editor?.textStorage, storage !== watched else { return }
        unwatch()
        watched = storage
        NotificationCenter.default.addObserver(self, selector: #selector(edited), name: NSTextStorage.didProcessEditingNotification, object: storage)
        NotificationCenter.default.addObserver(self, selector: #selector(selected), name: NSTextView.didChangeSelectionNotification, object: editor)
        drawHeard()
    }

    private func unwatch() {
        NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: nil)
        watched = nil
    }

    @objc private func edited(_ note: Notification) {
        guard active, let draft, let storage = note.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        let written = draft.takesWrite(of: storage.length)
        if !written { owedSelection = nil }
        if draft.offered { DispatchQueue.main.async { [weak self] in self?.takeOffer() } }
        guard draft.followsWords || owedSelection != nil else { return }
        let now = storage.editedRange
        draft.report(written ? nil : EditedRange(range: now.location..<(now.upperBound - storage.changeInLength), count: now.length))
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if written { applySelection() }
            drawHeard()
            self.draft?.composed()
        }
    }

    @objc private func selected(_ note: Notification) {
        guard draft?.dictating == true else { return }
        DispatchQueue.main.async { [weak self] in self?.draft?.composed() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(cameForward), name: NSWindow.didBecomeKeyNotification, object: window)
        FaceEscapes.join(self)
        Self.mounted.add(self)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, let window, !isHiddenOrHasHiddenAncestor, event.window === window, let editor else { return event }
            land()
            watch()
            if let onPaste,
               event.charactersIgnoringModifiers?.lowercased() == "v",
               event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
                let providers = ChatAttachmentTypeResolver.clipboardAttachmentProviders()
                guard !providers.isEmpty else { return event }
                onPaste(providers)
                return nil
            }
            guard !event.modifierFlags.contains(.command),
                  !event.modifierFlags.contains(.control), !editor.hasMarkedText() else { return event }
            if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
               event.keyCode != 53, suggestionKey?(event.keyCode) == true || reads(event.keyCode) {
                return nil
            }
            if (event.keyCode == 36 || event.keyCode == 76),
               breaksLines, event.modifierFlags.contains(.shift),
               !event.modifierFlags.contains(.option) {
                editor.insertText("\n", replacementRange: editor.selectedRange())
                return nil
            }
            guard event.keyCode == 48 else { return event }
            if event.modifierFlags.contains(.option) {
                editor.insertText("\t", replacementRange: editor.selectedRange())
            } else if move?(event.modifierFlags.contains(.shift)) != true {
                if event.modifierFlags.contains(.shift) {
                    window.selectPreviousKeyView(editor)
                } else {
                    window.selectNextKeyView(editor)
                }
            }
            return nil
        }
    }

    private func reads(_ key: UInt16) -> Bool {
        guard let draft, key == 116 || key == 121 || (key == 126 && draft.text.isEmpty && !draft.dictating),
              let transcript = TranscriptTextView.standing(in: window, for: draft.sessionId) else { return false }
        if key == 126 {
            guard let said = transcript.lastSaid else { return false }
            draft.edit(said)
        } else { transcript.turnPage(up: key == 116) }
        return true
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        coming = nil
        arrival = nil
        unwatch()
        if draft?.editor === self { draft?.editor = nil }
    }
}
