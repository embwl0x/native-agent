import Foundation
// Blueprint: | `CognitiveCareProvenance.swift` | Trusted care speaker evidence and normalized principal keys |

public struct CognitiveCareProvenance: Sendable, Equatable {
    public var speaker: String
    public var trusted: Bool
    public var appAuthored: Bool
    public var source: String
    public var at: Date
    public static let senderMetadataKey = "otherSender"

    public init(speaker: String, trusted: Bool, appAuthored: Bool, source: String, at: Date) {
        self.speaker = Self.personKey(speaker)
        self.trusted = trusted
        self.appAuthored = appAuthored
        self.source = source
        self.at = at
    }

    public static func personKey(_ raw: String) -> String {
        personKey(raw, aliases: [:])
    }

    public static func personKey(_ raw: String, aliases: [String: String]) -> String {
        var key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let peer = key.hasPrefix("peer:") ? key : "peer:" + key
        key = aliases[key] ?? aliases[peer] ?? key
        if key.hasPrefix("peer:") { key.removeFirst(5) }
        if key.hasPrefix("bot:") { key = "bot-" + key.dropFirst(4) }
        return key
    }

    static func independentPersonKey(_ key: String) -> Bool {
        key == CognitiveCare.ownerKey || key == "self"
            || (key.hasPrefix("bot-") && UUID(uuidString: String(key.dropFirst(4))) != nil)
    }
}
