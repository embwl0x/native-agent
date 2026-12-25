import Foundation
// Blueprint: | `WordlessMessage.swift` | The words older messages were saved with when only a file was sent, read back as no words |

public enum WordlessMessage {
    private static let standIns: Set<String> = [
        "(see attachments)",
        "[The user sent a file with no caption. Read it and respond.]",
        "[The user sent an image with no caption. Look at it and respond.]",
    ]

    public static func isStandIn(_ content: String) -> Bool {
        standIns.contains(content.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func spoken(_ content: String, attached: Bool) -> String {
        attached && isStandIn(content) ? "" : content
    }
}
