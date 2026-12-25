import Foundation
// Blueprint: | `NAPhoneForegroundPresence.swift` | Signed phone activity and verification window |

public enum NAPhoneForegroundPresence {
    public static let statusKey = "phone.foreground"
    public static let sessionKey = "phone.session"
    public static let beat: TimeInterval = 30
    public static let window: TimeInterval = 60

    public static func signedValue(secret: Data, facts: [String: String] = [:]) throws -> String {
        let message = try BridgeMessage.make(sender: "ios", text: "",
            metadata: facts.merging(["kind": statusKey]) { _, kind in kind }).signed(with: secret)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(message), as: UTF8.self)
    }

    public static func read(value: String, writtenAt: Date?, secret: Data) throws -> (at: Date, facts: [String: String]) {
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
        return (writtenAt, message.metadata ?? [:])
    }
}
