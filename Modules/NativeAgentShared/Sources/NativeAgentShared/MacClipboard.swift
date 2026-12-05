#if os(macOS)
import AppKit
#endif
// Blueprint: | `MacClipboard.swift` | Main-actor replacement of the Mac pasteboard with plain text |

#if os(macOS)
public enum MacClipboard {
    @MainActor
    public static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
#endif
