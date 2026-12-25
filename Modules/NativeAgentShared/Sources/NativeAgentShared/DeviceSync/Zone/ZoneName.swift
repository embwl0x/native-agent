import Foundation
// Blueprint: | `ZoneName.swift` | The names both devices work out for themselves: the pairing's zone, a message, its files, its answer, a conversation, the newest rows, what stands now, one of the agent's pages, a device, a letter and the bell |

public enum ZoneName {
    public static let order = "order"
    public static let newest = "newest"
    public static let now = "now"
    public static let bell = "bell"

    public static let zonePrefix = "conversation-"

    public static func zone(pairing secret: Data) -> String { zone(fingerprint: BridgeMessage.pairingFingerprint(secret) ?? "none") }

    public static func zone(fingerprint: String) -> String { zonePrefix + fingerprint }

    public static func message(_ id: String, in session: String) -> String {
        "m." + short(session) + "." + id.uppercased()
    }

    public static func answer(to message: String) -> UUID {
        TranscriptMessageID.derived("answer:" + message.uppercased())
    }

    public static func conversation(_ session: String) -> String { "c." + short(session) }

    public static func device(_ id: String) -> String { "d." + short(id) }

    public static func file(_ index: Int, of message: String) -> String { "f." + message + "." + String(index) }

    public static func holder(of file: String) -> (message: String, index: Int)? {
        guard file.hasPrefix("f."), let dot = file.lastIndex(of: "."), let index = Int(file[file.index(after: dot)...]) else { return nil }
        return (String(file[..<dot].dropFirst(2)), index)
    }

    public static func page(_ id: String) -> String { "p." + short(id) }

    public static func isPage(_ name: String) -> Bool { name.hasPrefix("p.") }

    public static func letter(_ id: String) -> String { "l." + short(id) }

    private static func short(_ text: String) -> String { String(SHA256Hex.of(utf8: text).prefix(24)) }
}
