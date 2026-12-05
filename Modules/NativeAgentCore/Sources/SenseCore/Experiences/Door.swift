// Blueprint: | `Door.swift` | Conversation delivery destination and route identity |

/// One of the user's doors. Its obligation key is `deliver:<surface>`; its address is the obligation's `to`.
public enum Door: Hashable, Sendable {
    case phone, mac
    case telegram(chat: String, thread: String?)
    case slack(channel: String, thread: String?)
    case conversation(String)

    /// The user's doors: the phone always, the thread it came from, and the Mac, which is let go at send time
    /// when the user is not at it. The phone is let go at send time when none is paired with this Mac.
    public static func person(thread: Door?) -> [Door] { [.phone] + [thread].compactMap { $0 } + [.mac] }

    public var key: String { "deliver:" + surface }

    public var surface: String {
        switch self {
        case .phone: "phone"
        case .mac: "mac"
        case .telegram: "telegram"
        case .slack: "slack"
        case .conversation: "conversation"
        }
    }

    public var address: String {
        switch self {
        case .phone, .mac: surface
        case .telegram(let place, let thread), .slack(let place, let thread): ([surface, place] + [thread].compactMap { $0 }).joined(separator: ":")
        case .conversation(let session): "conversation:" + session
        }
    }

    public init?(address: String) {
        let parts = address.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        var values = parts.makeIterator()
        switch (values.next(), values.next(), values.next()) {
        case ("phone", nil, nil): self = .phone
        case ("mac", nil, nil): self = .mac
        case ("telegram", .some(let place), let thread): self = .telegram(chat: place, thread: thread)
        case ("slack", .some(let place), let thread): self = .slack(channel: place, thread: thread)
        case ("conversation", .some, _): self = .conversation(String(address.dropFirst("conversation:".count)))
        default: return nil
        }
    }
}
