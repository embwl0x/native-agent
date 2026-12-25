import Foundation
// Blueprint: | `WaitingFace.swift` | `WaitingFace`, `WaitingMatter`: what waits on the user, each matter once with its line, its whole words, the question with them as it was asked (`asked`), where it opens, the answers it has, whose words it carries and every record it stands for; an answer is drawn only beside the whole words, and the count is known only when every source was read |

public struct WaitingMatter: FaceValue, Identifiable {
    public enum Kind: String, Codable, Sendable { case approval, inbox, desk, execution, phone, agent }

    public var id: String { "waiting:" + kind.rawValue + ":" + ref }
    public let kind: Kind
    public let ref: String
    public let title: String
    public let line: String
    public let detail: String
    public let state: String
    public let location: String?
    public let since: String
    public let symbol: String?
    public let open: String?
    public let card: String?
    public let session: String?
    public let actions: [PartFace.Action]
    public let sources: [String]
    public let records: Set<String>

    public init(kind: Kind, ref: String, title: String, line: String, detail: String, state: String, location: String? = nil,
                since: String, symbol: String? = nil, open: String?, card: String? = nil, session: String? = nil,
                actions: [PartFace.Action] = [], sources: [String] = [], records: Set<String> = []) {
        (self.kind, self.ref, self.title, self.line, self.detail, self.state) = (kind, ref, title, line, detail, state)
        (self.location, self.since, self.symbol, self.open, self.card) = (location, since, symbol, open, card)
        (self.session, self.actions, self.sources, self.records) = (session, actions, sources, records.union([ref] + [card].compactMap { $0 }))
    }

    public var rowID: String { card ?? id }

    public var asked: String {
        let begins = title.hasSuffix("…") ? String(title.dropLast()) : title
        return detail.hasPrefix(begins) ? detail : detail.isEmpty ? title : title + "\n\n" + detail
    }

    public func row(id: String? = nil, value: String? = nil, open: String? = nil, whole: Bool = false) -> PartFace.Row {
        let words = whole ? detail : line
        return .init(id: id ?? rowID, title: title, detail: words.isEmpty ? nil : words, value: value, at: since.isEmpty ? nil : since,
                     symbol: symbol, tone: .attention, open: open ?? self.open,
                     actions: actions.isEmpty || words != detail ? nil : actions)
    }
}

public struct WaitingFace: FaceValue {
    public var matters: [WaitingMatter]
    public var unavailable: [String]
    public var isRead: Bool

    public init(matters: [WaitingMatter] = [], unavailable: [String] = [], isRead: Bool = false) {
        self.matters = matters
        self.unavailable = unavailable
        self.isRead = isRead
    }

    public var isWhole: Bool { isRead && unavailable.isEmpty }
    public var count: Int? { isWhole ? matters.count : nil }
    public var issue: String? { unavailable.isEmpty ? nil : unavailable.joined(separator: "\n") }

    public var records: Set<String> { matters.reduce(into: []) { $0.formUnion($1.records) } }
    public var readingSources: [String: [String]] {
        Dictionary(matters.filter { !$0.sources.isEmpty }.map { ($0.rowID, $0.sources) }, uniquingKeysWith: { first, _ in first })
    }

    public func refs(_ kind: WaitingMatter.Kind) -> Set<String> { Set(matters.lazy.filter { $0.kind == kind }.map(\.ref)) }

    public func section(id: String, title: String) -> PartFace.Section? {
        guard issue != nil || !matters.isEmpty else { return nil }
        return .init(id: id, title: title, style: .list, footer: issue.map { "I couldn't read everything that waits on you.\n" + $0 },
                     rows: matters.map { $0.row() })
    }

    public func matter(_ id: String) -> WaitingMatter? {
        matters.first { $0.id == id || $0.records.contains(id) || $0.records.contains("interaction:" + id) }
    }

    public func approval(over handle: String) -> WaitingMatter? {
        matters.first { $0.kind == .approval && $0.records.contains(handle) }
    }

    public var words: String? {
        guard isRead else { return nil }
        guard isWhole else { return matters.isEmpty ? "I can't read what waits on you" : "At least \(matters.count) waiting on you" }
        return matters.isEmpty ? nil : "\(matters.count) waiting on you"
    }
}
