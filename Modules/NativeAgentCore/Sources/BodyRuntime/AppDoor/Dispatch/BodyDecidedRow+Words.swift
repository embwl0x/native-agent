import Foundation
import NativeAgentShared
// Blueprint: | `BodyDecidedRow+Words.swift` | Say a decision the agent made on its own as one sentence, and several of one kind as one more |

extension BodyDecidedRow {
    struct Words: Sendable, Equatable {
        let title: String
        let name: String
        var several: (lead: String, tail: String)?

        func together(_ all: [(name: String, count: Int?)]) -> (title: String, detail: String?) {
            let times = BodyDecidedRow.times(BodyDecidedRow.sum(all.map { $0.count }))
            guard let several else { return (title + ", and more like it", times) }
            var seen: Set<String> = []
            let names = all.map { $0.name }.filter { seen.insert($0).inserted }
            guard names.count > 1 else { return (title, times) }
            let shown = names.prefix(3).joined(separator: ", ")
            return ("\(several.lead) \(names.count) \(several.tail)", names.count > 3 ? shown + " and \(names.count - 3) more" : shown)
        }

        static func == (left: Self, right: Self) -> Bool {
            left.title == right.title && left.name == right.name && left.several?.lead == right.several?.lead
                && left.several?.tail == right.several?.tail
        }
    }

    static func words(of matter: Experience) -> Words? {
        guard let kind = Self.kind(of: matter), let title = matter.face?.row?.title, let arrow = title.range(of: " → "),
              let opening = title.range(of: "I ran: ", options: .anchored) ?? title.range(of: "I allowed: ", options: .anchored),
              opening.upperBound <= arrow.lowerBound,
              let act = recordedAct(kind, ran: title.hasPrefix("I ran: ")) else { return nil }
        return words(act, who: String(title[opening.upperBound..<arrow.lowerBound]), what: String(title[arrow.upperBound...]))
    }

    private static func recordedAct(_ kind: String, ran: Bool) -> Act? {
        if let colon = kind.firstIndex(of: ":"), let act = Act(rawValue: String(kind[..<colon])) { return act }
        guard ran else { return kind.hasPrefix("Full Mac") || kind.hasPrefix("house.") ? nil : .allowed }
        return switch String(kind.prefix { $0 != "." }) {
        case "keep ability": .kept
        case "update ability": .improved
        case "re-enable ability": .reenabled
        default: .ran
        }
    }

    static func times(_ count: Int?) -> String? { count.flatMap { $0 > 1 ? "\($0) times" : nil } }

    static func sum(_ counts: [Int?]) -> Int? { counts.contains(nil) ? nil : counts.reduce(0) { $0 + ($1 ?? 0) } }

    private static func words(_ act: Act, who: String, what: String) -> Words {
        switch act {
        case .kept: return .init(title: "I kept a new ability: " + what, name: what, several: ("I kept", "new abilities"))
        case .improved: return .init(title: "I improved an ability: " + what, name: what, several: ("I improved", "of my abilities"))
        case .reenabled:
            return .init(title: "I switched an ability back on: " + what, name: what, several: ("I switched", "abilities back on"))
        case .did: return .init(title: mine(what), name: what)
        case .ran:
            let lead = who.hasPrefix("house.") ? "In my own time, I used" : "For \(who), I used"
            return .init(title: lead + " " + plain(what), name: plain(what), several: (lead, "things"))
        case .allowed:
            let peer = who.hasPrefix("house.") ? "another agent" : who, may = allowed[what] ?? "use " + plain(what)
            return .init(title: "I let \(peer) " + may, name: may, several: ("I let \(peer) do", "kinds of things"))
        }
    }

    private static let allowed = ["edit": "edit files", "delete": "delete files", "move": "move files", "read": "read files",
                                  "search": "search", "execute": "run commands", "fetch": "fetch pages", "think": "think",
                                  "other": "do something it didn't name"]

    private static func mine(_ what: String) -> String {
        let parts = what.split(separator: " ", maxSplits: 1).map(String.init)
        let named = parts.count > 1 ? plain(parts[1]) : ""
        return switch parts.first ?? "" {
        case "chat.clear": "I cleared a chat"
        case "mind.clear": "I cleared what I was thinking about"
        case "history.clear": "I cleared the activity history"
        case "backup.restore": "I went back to a copy of me"
        case "card.answer": "I answered a card of mine" + (named.isEmpty ? "" : ": " + named)
        case "provider.disconnect", "connector.disconnect": "I disconnected " + named
        case "connector.on": "I switched on " + named
        case "telegram.disconnect": "I disconnected Telegram"
        case "pairing.remove": "I unpaired a phone"
        case "inbox.archive", "inbox.dismiss": "I put a note away"
        default: "I did this myself: " + plain(what)
        }
    }

    private static func plain(_ words: String) -> String {
        words.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ")
    }
}
