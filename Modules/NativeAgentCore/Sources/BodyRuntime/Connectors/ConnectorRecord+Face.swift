import Foundation
import NativeAgentShared
import DeskCore
// Blueprint: | `ConnectorRecord+Face.swift` | Present connector descriptions, access labels and checked status text |

extension ConnectorRecord {
    public var connectionStatusText: String { ConnectorFaceState(self).statusText }

    var connectionAccessLabel: String? {
        switch riskClass {
        case "network_read": "Reads the web"
        case "network_write": "Can change things online"
        case "file_access": "Reads your files"
        default: nil
        }
    }

    var connectionDescription: String {
        switch id {
        case "shortcuts": "Run Apple Shortcuts for Desk tasks, Diagnostics, status, and chat."
        case "telegram": "Talk with me from Telegram. Only people and group chats you approve can message me, and everyone in an approved group can."
        case "browser": "I browse in a window you can watch, and keep a record of what I looked at."
        case "local_files": "Folders you have approved as workspaces, which I can search and read."
        default: description
        }
    }
}
