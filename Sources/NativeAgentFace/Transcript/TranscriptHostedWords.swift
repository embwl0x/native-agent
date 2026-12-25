import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `TranscriptHostedWords.swift` | A person's own press on words a hosted view of the transcript draws (`TranscriptHostedPress`), known by the text view under it or by the ground laid behind selectable words (`TranscriptHostedWords`), and never one on a control among them, tells the document, which lets go of the words held before |

struct TranscriptHostedWords: NSViewRepresentable {
    let selects: Bool

    func makeNSView(context: Context) -> Ground { Ground() }
    func updateNSView(_ ground: Ground, context: Context) { ground.selects = selects }

    final class Ground: NSView {
        fileprivate var selects = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
}

@MainActor
final class TranscriptHostedPress {
    private var monitor: Any?

    func follow(_ text: TranscriptTextView) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard text.window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak text] event in
            if let text, NativePersonInput.isPress(event), Self.isOnWords(event, in: text) { text.controller?.pressedHostedWords() }
            return event
        }
    }

    isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    private static func isOnWords(_ event: NSEvent, in text: TranscriptTextView) -> Bool {
        guard let window = text.window, event.window === window, let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
              hit.isDescendant(of: text), text.controller?.attachments.hosts(hit) == true else { return false }
        if let words = hit as? NSTextView { return !words.isEditable && words.isSelectable }
        var host = hit
        while let next = host.superview, next !== text { host = next }
        let under = grounds(in: host).filter { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) }
        return !under.isEmpty && under.allSatisfy(\.selects)
    }

    private static func grounds(in view: NSView) -> [TranscriptHostedWords.Ground] {
        if let ground = view as? TranscriptHostedWords.Ground { return ground.isHiddenOrHasHiddenAncestor ? [] : [ground] }
        return view.subviews.flatMap { grounds(in: $0) }
    }
}
