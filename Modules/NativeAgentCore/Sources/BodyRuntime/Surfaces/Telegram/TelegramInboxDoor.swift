import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TelegramInboxDoor.swift` | Inbox port for Telegram approval prompt receipt and delivery. |

public struct TelegramInboxDoor: Sendable {
    public let row: @Sendable (_ matter: String) async throws -> PartFace.Row?
    public let act: @Sendable (_ matter: String, _ action: String, _ chat: String, _ sender: String) async throws -> String?

    public init(row: @escaping @Sendable (_ matter: String) async throws -> PartFace.Row?,
                act: @escaping @Sendable (_ matter: String, _ action: String, _ chat: String, _ sender: String) async throws -> String?) {
        self.row = row
        self.act = act
    }
}
