import Foundation
import NativeAgentShared
// Blueprint: | `ShareSending.swift` | The share extension's own road to the Mac: the message signed once and kept, then written into the conversation as it was kept, by the same pen as the app |

enum ShareSending {
    @concurrent static func save(id: UUID, note: String, text: String, files: [MultimodalAttachment],
                                 pairing: String?, place: SharedChatPlace?) async throws -> (SharedChatItem, URL) {
        let item = try signed(SharedChatInbox.item(id: id, note: note, words: text, attachments: files, pairing: pairing, place: place))
        return (item, try SharedChatInbox.save(item))
    }

    private static func signed(_ item: SharedChatItem) throws -> SharedChatItem {
        guard let place = item.place, var metadata = place.metadata,
              let key = SharedPairingKey.read(), BridgeMessage.pairingFingerprint(key) == item.pairingFingerprint else { return item }
        metadata[BridgeMessage.shareKey] = "true"
        return item.signed(try BridgeMessage.make(
            id: item.id.uuidString, sender: "ios", text: item.text, handed: item.handed, sessionID: place.sessionID, metadata: metadata,
            attachments: item.attachments.isEmpty ? nil : item.attachments, timestamp: item.createdAt).signed(with: key))
    }

    @concurrent static func send(_ message: BridgeMessage, pressed: Date) async throws {
        guard let key = SharedPairingKey.read(), message.verifySignature(secret: key) else { throw DeviceSyncError.unauthorized }
        let transport = try DeviceSyncTransportResolver.makeCloudKitTransport(
            role: .ios, containerIdentifier: NativeAgentICloudBridgeConstants.containerID)
        _ = try await UserPen(secret: key, through: transport).say(message, during: .waits, pressed: pressed)
    }
}
