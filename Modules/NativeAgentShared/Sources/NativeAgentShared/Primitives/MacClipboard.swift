#if os(macOS)
import AppKit
#endif
// Blueprint: | `MacClipboard.swift` | Checked main-actor replacement of the Mac pasteboard with plain text |

#if os(macOS)
@MainActor public enum MacClipboard {
    public static let copyFailure = "The Mac clipboard did not accept this text."

    public static func copy(_ text: String) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }

    public static func copyForUser(_ text: String) {
        if !copy(text) {
            _ = NSApp.presentError(PartCallError(code: "clipboard_unavailable", message: copyFailure))
        }
    }
}
#endif
