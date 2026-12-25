// Blueprint: | `AgentScreen+Doors.swift` | Which door a message was spoken through |

extension AgentScreen {
    static let userDoors = ["chat": "Mac chat", "telegram": "Telegram", "ios": "iPhone", "slack": "Slack"]

    package static func door(_ surface: String) -> String? {
        userDoors[surface.lowercased()] ?? (surface.hasSuffix("-bridge") ? "bridge" : nil)
    }
}
