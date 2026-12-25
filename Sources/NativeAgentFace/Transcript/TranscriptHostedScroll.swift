import AppKit
import NativeAgentShared
// Blueprint: | `TranscriptHostedScroll.swift` | An up-and-down scroll over a hosted view that only scrolls sideways (a wide table, a picture row) goes to the chat, decided once where the gesture starts and held through its glide |

@MainActor
final class TranscriptHostedScroll {
    private enum Way { case hosted, open, chat }

    private var monitor: Any?
    private var way = Way.hosted
    private var held: NSEvent?

    func follow(_ text: TranscriptTextView) {
        stop()
        guard text.window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak text] event in
            guard let self, let text, let chat = text.enclosingScrollView else { return event }
            switch self.route(event, over: text) {
            case .hosted: return event
            case .open: return nil
            case .chat:
                if let held = self.held { chat.scrollWheel(with: held) }
                self.held = nil
                chat.scrollWheel(with: event)
                return nil
            }
        }
    }

    isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        way = .hosted
        held = nil
    }

    private func route(_ event: NSEvent, over text: TranscriptTextView) -> Way {
        if event.phase.isEmpty, event.momentumPhase.isEmpty {
            return Self.leans(event) == .chat && Self.isOverSideways(event, in: text) ? .chat : .hosted
        }
        if event.phase.contains(.mayBegin) || event.phase.contains(.began) {
            held = nil
            way = Self.isOverSideways(event, in: text) ? .open : .hosted
        }
        guard way == .open else { return way }
        way = Self.leans(event)
        if way == .open, event.phase.contains(.began) { held = event }
        if way == .hosted, let held {
            self.held = nil
            held.window?.sendEvent(held)
        }
        return way
    }

    private static func leans(_ event: NSEvent) -> Way {
        let across = abs(event.scrollingDeltaX), along = abs(event.scrollingDeltaY)
        return across == 0 && along == 0 ? .open : across > along ? .hosted : .chat
    }

    private static func isOverSideways(_ event: NSEvent, in text: TranscriptTextView) -> Bool {
        guard let window = text.window, event.window === window, let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
              hit.isDescendant(of: text), text.controller?.attachments.hosts(hit) == true else { return false }
        var sideways = false
        var next: NSView? = hit
        while let view = next, view !== text {
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                if document.frame.height > scroll.contentView.bounds.height + 1, scroll.hasVerticalScroller || !scroll.hasHorizontalScroller { return false }
                sideways = true
            }
            next = view.superview
        }
        return sideways
    }
}
