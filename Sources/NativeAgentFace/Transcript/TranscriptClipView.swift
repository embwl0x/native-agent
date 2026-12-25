import AppKit
// Blueprint: | `TranscriptClipView.swift` | `TranscriptClipView`: the transcript's clip, where a conversation shorter than its window rests at its own top while the find line has room above it, and can be scrolled down out from under the line |

final class TranscriptClipView: NSClipView {
    var room: CGFloat = 0

    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposed)
        guard room > 0, let insets = enclosingScrollView?.contentInsets, let document = documentView else { return bounds }
        let resting = room - insets.top
        guard document.frame.height + insets.bottom - proposed.height < resting else { return bounds }
        bounds.origin.y = min(max(proposed.origin.y, -insets.top), resting)
        return bounds
    }
}
