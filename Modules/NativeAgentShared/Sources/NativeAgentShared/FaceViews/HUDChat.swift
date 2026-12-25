// Blueprint: | `HUDChat.swift` | `HUDChat`: the three sizes the HUD's chat has, away in the card, small beside it, or full (`open` to the agent); `folded` is read as away |

public enum HUDChat: String, Codable, Sendable {
    case away, small
    case full = "open"

    public init?(named name: String) {
        self.init(rawValue: name == "folded" ? "away" : name)
    }
}
