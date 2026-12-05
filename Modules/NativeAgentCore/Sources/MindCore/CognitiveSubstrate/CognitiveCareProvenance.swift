import Foundation
// Blueprint: | `CognitiveCareProvenance.swift` | Trusted care speaker evidence and normalized principal keys |

public struct CognitiveCareProvenance: Sendable, Equatable {
    public var speaker: String
    /// The user, or a peer the user trusts. An untrusted peer moves only an existing care: no birth, revival, stance or gap.
    public var trusted: Bool
    /// The app wrote the incoming words (the wander hour). Only what the agent's reply did counts.
    public var appAuthored: Bool
    public var source: String
    public var at: Date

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

    /// Relationship identity follows the address book's explicit `who` link. This is never a trust principal: grants still belong to attested doors.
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
