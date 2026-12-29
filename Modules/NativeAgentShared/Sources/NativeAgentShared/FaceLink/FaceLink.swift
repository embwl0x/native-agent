import Foundation
// Blueprint: | `FaceLink.swift` | Typed destinations for a chat, a message in a chat, pages, cards, dreams, web links, a letter in Mail or a conversation in Messages, and the Mac's Internet Accounts |

public enum FaceLink: Equatable, Sendable {
    case chat(String)
    case message(String, session: String)
    case page(String, item: String?)
    case approval(String)
    case card(String)
    case dream(String)
    case url(URL)
    case letter(URL)
    case internetAccounts

    var session: String? {
        switch self {
        case .chat(let session), .message(_, let session): session
        default: nil
        }
    }

    public static let internetAccountsPane = "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension"

    public init?(_ link: String) {
        guard let colon = link.firstIndex(of: ":") else { return nil }
        let target = String(link[link.index(after: colon)...])
        guard !target.isEmpty else { return nil }
        switch link[..<colon] {
        case "chat": self = .chat(target)
        case "message":
            guard let slash = target.lastIndex(of: "/"), slash > target.startIndex, target.index(after: slash) < target.endIndex else { return nil }
            self = .message(String(target[target.index(after: slash)...]), session: String(target[..<slash]))
        case "approval": self = .approval(target)
        case "card": self = .card(target)
        case "dream": self = .dream(target)
        case "page":
            let parts = target.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let page = parts.first, !page.isEmpty else { return nil }
            self = .page(page, item: parts.dropFirst().first.flatMap { $0.isEmpty ? nil : $0 })
        case "url":
            guard let url = URL(string: target), ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return nil }
            self = .url(url)
        case "letter":
            guard let url = URL(string: target), ["message", "sms"].contains(url.scheme?.lowercased()) else { return nil }
            self = .letter(url)
        case "settings":
            guard target == "accounts" else { return nil }
            self = .internetAccounts
        default: return nil
        }
    }
}
