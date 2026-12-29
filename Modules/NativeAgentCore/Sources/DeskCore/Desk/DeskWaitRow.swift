import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DeskWaitRow.swift` | `DeskWaitRow`: the row a piece of work waits for, by who, what kind and about what, the one text of what each kind takes, which field does not fit, whether a committed experience is it, which one message of the agent's a wait is bound to, the letter or text a person's address or number is matched by, and which decisions the user made themself |

package struct DeskWaitRow: Sendable, Equatable {
    package enum Kind: String, CaseIterable, Sendable {
        case message, act, answer, result, arrival

        package var form: String {
            switch self {
            case .message: "{row:{kind:\"message\",who:\"user\", contact, email or phone,about:<door, conversation, sent id, or for user reply:id or about:words, optional>}}"
            case .act: "{row:{kind:\"act\",about:<my own action id, like agent.send>}}"
            case .answer: "{row:{kind:\"answer\",about:<card id>}} (the user's answer; a contact's is a message)"
            case .result: "{row:{kind:\"result\",about:<job or helper id>, or who:<contact>}}"
            case .arrival: "{row:{kind:\"arrival\",about:\"here\" or \"away\"}}"
            }
        }
    }

    package static let forms = Kind.allCases.map(\.form).joined(separator: ", ")

    package struct Misfit: Error, Equatable {
        package let field: String
        package let takes: String
    }

    package static let user = "user"
    package static let agent = "agent"
    package static let answering = "answering"

    package enum Binding: String { case about, reply, conversation, card }

    package static func userBinding(_ text: String) -> (kind: Binding, value: String)? {
        guard text.count <= 4096, !text.contains("\u{0}"), let colon = text.firstIndex(of: ":"),
              let kind = Binding(rawValue: String(text[..<colon])) else { return nil }
        let value = String(text[text.index(after: colon)...])
        guard !value.isEmpty, value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              kind == .about || !value.contains(where: \.isWhitespace) else { return nil }
        if kind == .about, !value.contains(where: { $0.isLetter || $0.isNumber }) { return nil }
        return (kind, value)
    }

    package var userMessage: Bool { kind == .message && who == Self.user }

    package var binding: (kind: Binding, value: String)? {
        userMessage ? about.flatMap(Self.userBinding) : nil
    }

    package var subject: String? {
        guard kind == .message, person == nil, let value = about.flatMap(Self.userBinding), value.kind == .about else { return nil }
        return value.value
    }
    package var hearsWords: Bool { kind == .message && person == nil && letter == nil && send == nil }
    package var speakerName: String?
    package var userWords: String? { userWait("your") ?? contactWait }

    private var contactWait: String? {
        let name: String
        if let speakerName { name = speakerName }
        else if let who, who.hasPrefix("peer:") || who.hasPrefix("bot:") { name = String(who.drop(while: { $0 != ":" }).dropFirst()) }
        else { return nil }
        if kind == .result { return name + "’s report" }
        guard kind == .message else { return nil }
        if let send { return name + "’s answer to my message " + String(send.prefix(8)) }
        if let subject { return "a message from " + name + " about " + subject }
        return "the next message from " + name + (about.map { " in " + $0 } ?? "")
    }

    private func userWait(_ whose: String) -> String? {
        if kind == .answer { return whose + (about.map { " answer to card " + $0 } ?? " next card answer") }
        guard userMessage else { return nil }
        if let binding {
            switch binding.kind {
            case .about: return whose + " message about " + binding.value
            case .reply:
                if binding.value.hasPrefix("answer:") { return whose + " answer to my question " + String(binding.value.dropFirst(7).prefix(8)) }
                return whose + " answer to my message " + binding.value
            case .conversation: return whose + " message in " + binding.value
            case .card: return whose + " answer to card " + binding.value
            }
        }
        return whose + " next message" + (about.map { " on " + $0 } ?? "")
    }

    private static let sendPrefix = "send:"

    package let kind: Kind
    package let who: String?
    package let about: String?

    package static func == (left: Self, right: Self) -> Bool {
        left.kind == right.kind && left.who == right.who && left.about == right.about
    }

    package init?(kind: Kind, who: String? = nil, about: String? = nil) {
        guard Self.misfit(kind, who: who, about: about) == nil else { return nil }
        self.kind = kind
        self.who = kind == .act ? Self.agent : [.answer, .arrival].contains(kind) ? Self.user : who
        self.about = about
    }

    package init?(answerTo send: String, from contact: String) {
        self.init(kind: .message, who: contact, about: Self.sendPrefix + send)
    }

    package var send: String? {
        guard kind == .message, let about, about.hasPrefix(Self.sendPrefix) else { return nil }
        return String(about.dropFirst(Self.sendPrefix.count))
    }

    package var person: String? { kind == .message ? who.flatMap(Happening.Letter.address) : nil }

    package var letter: String? {
        guard kind == .message, send == nil, subject == nil, let about else { return nil }
        if about.contains("@") { return person != nil || who == nil ? Happening.Letter.named(about.hasPrefix("mail:") ? String(about.dropFirst(5)) : about) : nil }
        return person == nil ? nil : UUID(uuidString: about)?.uuidString
    }

    package func letter(in news: Happening) -> Int? {
        guard person != nil || letter != nil else { return nil }
        guard let letters = news.letters else { return nil }
        return letters.indices.first { index in
            let one = letters[index]
            return one.withdrawn != true && person.map(one.isFrom) != false && letter.map { one.answers?.contains($0) == true } != false
        }
    }

    private static func misfit(_ kind: Kind, who: String?, about: String?) -> Misfit? {
        let field: String? = switch kind {
        case .message: who == agent || (who == nil && about == nil) ? "who" : nil
        case .act: who != nil && who != agent ? "who" : about == nil ? "about" : nil
        case .answer: who != nil && who != user ? "who" : nil
        case .result: who == nil && about == nil ? "about" : nil
        case .arrival: who != nil && who != user ? "who" : about != "here" && about != "away" ? "about" : nil
        }
        return field.map { Misfit(field: $0, takes: "as this kind takes it: " + kind.form) }
    }

    package init?(_ value: JSONValue?) {
        guard case .success(let row) = Self.read(value) else { return nil }
        self = row
    }

    package static func read(_ value: JSONValue?) -> Result<DeskWaitRow, Misfit> {
        guard let fields = value?.objectValue, let kind = fields["kind"]?.stringValue.flatMap(Kind.init) else {
            return .failure(Misfit(field: "kind", takes: "one of these: " + forms))
        }
        var texts: [String: String] = [:]
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) where key != "kind" {
            guard key == "who" || key == "about" else {
                return .failure(Misfit(field: key, takes: "left out; this kind takes " + kind.form))
            }
            guard value != .null else { continue }
            guard let text = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), text.count <= 4096,
                  !text.contains("\u{0}") else {
                return .failure(Misfit(field: key, takes: "words, as this kind takes them: " + kind.form))
            }
            texts[key] = text.isEmpty ? nil : text
        }
        if let wrong = Self.misfit(kind, who: texts["who"], about: texts["about"]) { return .failure(wrong) }
        guard let row = DeskWaitRow(kind: kind, who: texts["who"], about: texts["about"]) else {
            return .failure(Misfit(field: "kind", takes: "one of these: " + forms))
        }
        return .success(row)
    }

    package var json: JSONValue {
        var fields: [String: JSONValue] = ["kind": .string(kind.rawValue)]
        if let who { fields["who"] = .string(who) }
        if let about { fields["about"] = .string(about) }
        return .object(fields)
    }

    package var words: String {
        if let words = userWait("the user's") ?? contactWait { return words }
        if let send { return "the answer to my message " + String(send.prefix(8)) }
        if letter != nil { return "the reply to my letter" + (person.map { " from " + $0 } ?? "") }
        return switch kind {
        case .message:
            (who.map { "the next message from " + $0 } ?? "the next message")
                + (about.map { " in " + $0 } ?? "")
        case .act: "my next " + (about ?? "act")
        case .answer: about.map { "the answer to card " + $0 } ?? "the user's next answer to a card"
        case .result: "what comes back" + (who.map { " from " + $0 } ?? "") + (about.map { " on " + $0 } ?? "")
        case .arrival: about == "here" ? "the user arriving" : "the user stepping away"
        }
    }

    package var rows: Set<Experience.Kind> {
        if userMessage { return [.heard] }
        if send != nil { return [.message] }
        if person != nil || letter != nil { return [.happening] }
        return switch kind {
        case .message: [.heard, .happening]
        case .act: [.act]
        case .answer: [.decision]
        case .result, .arrival: [.happening]
        }
    }

    package static func answeredByUser(_ row: Experience) -> Bool {
        guard let decision = row.owes["decide"], decision.phase == .accepted, row.outcome?.status != "canceled",
              let source = decision.evidence?.source else { return false }
        return source == Matter.approvals || source.hasPrefix(Matter.conversations)
    }

    package func matches(_ row: Experience, named: Set<String>) -> Bool {
        guard rows.contains(row.kind) else { return false }
        if let send { return row.id == send && row.owes["answer"]?.phase.isSettled == true }
        switch kind {
        case .message:
            if row.kind == .heard, row.face == nil { return false }
            if userMessage {
                guard isUser(row.attribution?.speaker), row.face?.from == "person" else { return false }
                switch binding?.kind {
                case .about: return true
                case .reply:
                    if let reply = row.attribution?.relay.replyTo, named.contains(reply) { return true }
                    return !named.isDisjoint(with: row.cause) || row.evidence.contains { $0.source == Self.answering && named.contains($0.id) }
                case .conversation, nil: return heardIn(row, named)
                case .card: return false
                }
            }
            if row.kind == .heard { return spoke(row) && (subject != nil || heardIn(row, named)) }
            if person != nil || letter != nil { return row.happening.flatMap(letter(in:)) != nil }
            guard let news = row.happening, news.kind == .returned else { return false }
            if let who, who.hasPrefix("bot:"), news.subject.caseInsensitiveCompare(who) == .orderedSame,
               news.once.hasPrefix("helper-brief:") { return (subject != nil || about == nil) && cameFrom(news) }
            guard news.subject.hasPrefix("conversation:") else { return false }
            return cameFrom(news) && (subject != nil || about == nil || named.contains { news.subject == "conversation:" + $0 })
        case .act:
            guard row.outcome?.status == "ok" else { return false }
            return row.outcome.map { named.contains($0.domain) } == true || row.claims.contains { $0.evidence.contains { named.contains($0.id) } }
        case .answer:
            return row.owes["decide"]?.phase.isSettled == true && (about == nil || named.contains(row.id))
        case .result:
            guard let news = row.happening, news.kind == .returned else { return false }
            return cameFrom(news) && (about == nil || named.contains { news.subject == $0 || news.subject.hasSuffix(":" + $0) })
        case .arrival:
            return row.happening?.signal == (about == "here" ? "person.here" : "person.away")
        }
    }

    private func isUser(_ speaker: MessageAttribution.Speaker?) -> Bool {
        switch speaker {
        case .owner?: true
        case .person?: about == MyQueue.Door.slack.rawValue
        default: false
        }
    }

    private func spoke(_ row: Experience) -> Bool {
        guard let who else { return true }
        guard let speaker = row.attribution?.speaker else { return false }
        switch speaker {
        case .owner, .person: return false
        case .peer(let id): return who == "peer:" + id
        case .helper(let id): return who.caseInsensitiveCompare("bot:" + id) == .orderedSame
        case .myself, .body, .unknown: return false
        }
    }

    private func heardIn(_ row: Experience, _ named: Set<String>) -> Bool {
        about == nil || named.contains { name in
            row.attribution?.relay.conversationID == name || row.owes["answer"]?.to == "conversation:" + name
                || row.evidence.contains(.init(source: "conversation", id: name))
                || binding?.kind != .conversation && row.evidence.contains(.init(source: "door", id: name))
        }
    }

    private func cameFrom(_ news: Happening) -> Bool {
        guard let who else { return true }
        let peer = who.hasPrefix("peer:") ? "contact:" + who.dropFirst(5) : who
        return [who, peer, "contact:" + who].contains { news.door.caseInsensitiveCompare($0) == .orderedSame }
    }
}

extension MyQueue.When {
    package var row: DeskWaitRow? {
        switch self {
        case .userWrites(let about):
            if let binding = about.flatMap(DeskWaitRow.userBinding), binding.kind == .card {
                DeskWaitRow(kind: .answer, about: binding.value)
            } else {
                DeskWaitRow(kind: .message, who: DeskWaitRow.user, about: about)
            }
        case .userHere: DeskWaitRow(kind: .arrival, about: "here")
        case .userAway: DeskWaitRow(kind: .arrival, about: "away")
        case .afterCard(let card): DeskWaitRow(kind: .answer, about: card)
        case .ownTurn, .news, .signal, .at, .every: nil
        }
    }
}
