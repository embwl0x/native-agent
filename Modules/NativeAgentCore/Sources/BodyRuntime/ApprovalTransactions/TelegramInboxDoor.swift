import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TelegramInboxDoor.swift` | Inbox port for Telegram approval prompt receipt and delivery. |

/// The Inbox face as Telegram reaches it. `row` is a matter's row as the Inbox draws it now: nil when the face drew and holds no such row,
/// thrown when the face could not be read. `act` is the user's tap on one of that row's actions, through the user's Telegram door as
/// the verified sender (`sender`) in the verified chat (`chat`); it returns the act's words or throws its refusal.
public struct TelegramInboxDoor: Sendable {
    public let row: @Sendable (_ matter: String) async throws -> PartFace.Row?
    public let act: @Sendable (_ matter: String, _ action: String, _ chat: String, _ sender: String) async throws -> String?

    public init(row: @escaping @Sendable (_ matter: String) async throws -> PartFace.Row?,
                act: @escaping @Sendable (_ matter: String, _ action: String, _ chat: String, _ sender: String) async throws -> String?) {
        self.row = row
        self.act = act
    }
}
