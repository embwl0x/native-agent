import Foundation
// Blueprint: | `FaceLink.swift` | Typed destinations for chat, pages, cards, dreams and web links |

/// Where a row leads, read once for every door: one of the agent's own places, or a web page the user opens in their own browser (http or
/// https). Any other scheme would let editable prose open an arbitrary handler. Each door maps these places to its own.
public enum FaceLink: Equatable, Sendable {
    case chat(String)
    case page(String, item: String?)
    case approval(String)
    case card(String)
    case dream(String)
    case url(URL)

    public init?(_ link: String) {
        guard let colon = link.firstIndex(of: ":") else { return nil }
        let target = String(link[link.index(after: colon)...])
        guard !target.isEmpty else { return nil }
        switch link[..<colon] {
        case "chat": self = .chat(target)
        case "approval": self = .approval(target)
        case "card": self = .card(target)
        case "dream": self = .dream(target)
        case "page":
            let parts = target.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let page = parts.first, !page.isEmpty else { return nil }
            self = .page(page, item: parts.dropFirst().first.flatMap { $0.isEmpty ? nil : $0 })
        case "url":
            guard let url = URL(string: target), ["http", "https"].contains(url.scheme), url.host?.isEmpty == false else { return nil }
            self = .url(url)
        default: return nil
        }
    }
}
