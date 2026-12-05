import Foundation
// Blueprint: | `NAPhoneForegroundPresence.swift` | Signed phone activity and verification window |

public enum NAPhoneForegroundPresence {
    public static let statusKey = "phone.foreground"
    public static let beat: TimeInterval = 30
    public static let receiveInterval: TimeInterval = 0.75
    /// Recent contact requests fast reads; older contact cannot prove the phone left.
    public static let window: TimeInterval = 60

    public static func signedValue(secret: Data) throws -> String {
        let message = try BridgeMessage.make(sender: "ios", text: "",
            metadata: ["kind": statusKey]).signed(with: secret)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(message), as: UTF8.self)
    }

    /// Verified contact is a historical fact, dated by CloudKit and bound to this pair.
    public static func activityDate(value: String, writtenAt: Date?, secret: Data) throws -> Date {
        guard let writtenAt else {
            throw DeviceSyncError.underlying(message: "The iPhone contact record has no server date.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let message = try decoder.decode(BridgeMessage.self, from: Data(value.utf8))
        guard message.sender == "ios", message.metadata?["kind"] == statusKey,
              message.verifySignature(secret: secret) else {
            throw DeviceSyncError.underlying(message: "The iPhone contact record has no verified signature for this pairing.")
        }
        return writtenAt
    }
}
