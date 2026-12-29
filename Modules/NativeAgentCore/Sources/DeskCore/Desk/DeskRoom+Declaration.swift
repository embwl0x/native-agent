import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskRoom+Declaration.swift` | A step's local needs and order, fixed or occurrence-bound window edges and the last proved change in room |

extension DeskRoom {
    package static let form = form(for: "needs")
    package static func form(for key: String) -> String {
        "\(key):[{key, after?:key, one_of:[{start,end,minutes} or {pool,take,capacity}]}]. ISO edges or {start:eventID,minutes:-30} (or end, occurrence for repeats). Whole units."
    }

    package struct Declaration: Sendable {
        private enum Edge: Sendable, Equatable {
            case fixed(Date)
            case source(Int)

            func date(_ resolved: [Date]) -> Date {
                switch self {
                case .fixed(let value): value
                case .source(let index): resolved[index]
                }
            }
        }

        private enum Option: Sendable, Equatable {
            case time(Edge, Edge, Int)
            case amount(String, Int, Int)
        }

        private struct Row: Sendable {
            let key: String
            let after: String?
            let options: [Option]
        }

        private let rows: [Row]
        package let requests: [DeskStep.SourceTime.Request]
        package let hasTime: Bool
        package let count: Int
        package let choiceCount: Int

        package static func exceedsBound(_ json: JSONValue) -> Bool {
            guard let list = json.arrayValue else { return false }
            return list.count > DeskRoom.maximumNeeds || list.reduce(0, { $0 + ($1.objectValue?["one_of"]?.arrayValue?.count ?? 0) }) > DeskRoom.maximumChoices
        }

        package init?(_ json: JSONValue) {
            guard let list = json.arrayValue, !list.isEmpty, !Self.exceedsBound(json) else { return nil }
            var sources: [DeskStep.SourceTime.Request] = []
            func edge(_ value: JSONValue?) -> Edge? {
                if let text = value?.stringValue, let date = DeskClock.parseISO(text) { return .fixed(date) }
                guard let request = DeskStep.SourceTime.Request(value), request.edge != .due else { return nil }
                if let index = sources.firstIndex(of: request) { return .source(index) }
                sources.append(request)
                return .source(sources.count - 1)
            }
            func name(_ value: JSONValue?) -> String? {
                guard let text = value?.stringValue, text.trimmedNonEmpty == text, text.utf8.count <= 80,
                      text.rangeOfCharacter(from: .controlCharacters) == nil, !text.contains("/"), !text.contains("#") else { return nil }
                return text
            }
            var parsed: [Row] = []
            var keys = Set<String>()
            var timed = false
            var total = 0
            for raw in list {
                guard let fields = raw.objectValue, Set(fields.keys).isSubset(of: ["key", "after", "one_of"]),
                      let key = name(fields["key"]), keys.insert(key).inserted,
                      let values = fields["one_of"]?.arrayValue, !values.isEmpty else { return nil }
                let after = name(fields["after"])
                if fields["after"] != nil && after == nil { return nil }
                var options: [Option] = []
                for value in values {
                    guard let fields = value.objectValue, fields.count == 3 else { return nil }
                    let option: Option
                    if let pool = name(fields["pool"]), let take = fields["take"]?.exactIntegerValue, take > 0,
                       let capacity = fields["capacity"]?.exactIntegerValue, capacity >= 0 {
                        option = .amount(pool, take, capacity)
                    } else if let minutes = fields["minutes"]?.exactIntegerValue, minutes > 0,
                              let start = edge(fields["start"]), let end = edge(fields["end"]) {
                        if case .fixed(let a) = start, case .fixed(let b) = end, b <= a { return nil }
                        option = .time(start, end, minutes)
                        timed = true
                    } else { return nil }
                    guard !options.contains(option) else { return nil }
                    options.append(option)
                }
                total += options.count
                parsed.append(Row(key: key, after: after, options: options))
            }
            var pending = parsed
            var ordered = Set<String>()
            while !pending.isEmpty {
                guard let index = pending.firstIndex(where: { $0.after.map(ordered.contains) ?? true }) else { return nil }
                ordered.insert(pending.remove(at: index).key)
            }
            rows = parsed
            requests = sources
            hasTime = timed
            count = parsed.count
            choiceCount = total
        }

        package func resolved(owner: String, dates: [Date]) -> [Need]? {
            guard dates.count == requests.count else { return nil }
            return rows.map { row in
                let choices: [Choice] = row.options.map { option in
                    switch option {
                    case let .time(a, b, minutes): .time(start: a.date(dates), end: b.date(dates), minutes: minutes)
                    case let .amount(pool, take, capacity): .amount(pool: pool, take: take, capacity: capacity)
                    }
                }
                return Need(owner: owner, key: row.key, after: row.after, choices: choices)
            }
        }
    }

    package struct Standing: Equatable, Sendable {
        package let scope: String
        package let fits: Bool
        package let loss: String?

        package init(scope: String, fits: Bool, loss: String?) {
            self.scope = scope
            self.fits = fits
            self.loss = loss
        }

        init?(_ value: JSONValue) {
            guard let fields = value.objectValue, let scope = fields["scope"]?.stringValue,
                  let fits = fields["fits"]?.boolValue else { return nil }
            let loss = fields["loss"]?.stringValue
            if let loss, fits || UUID(uuidString: loss) == nil { return nil }
            self.init(scope: scope, fits: fits, loss: loss)
        }

        var json: JSONValue {
            var fields: [String: JSONValue] = ["scope": .string(scope), "fits": .bool(fits)]
            fields["loss"] = loss.map(JSONValue.string)
            return .object(fields)
        }
    }

    package static func open(_ items: [DeskItem], at now: Date) -> [MyQueue.Entry] {
        items.compactMap { item -> MyQueue.Entry? in
            guard item.step?.needs != nil, let entry = MyQueue.entry(item), entry.owedToPerson, !entry.peerBorn,
                  !item.isOwnWork, !item.isStopped, entry.step.status != .stopped, !MyQueue.isOver(entry, at: now) else { return nil }
            return entry
        }.sorted { $0.item.handle < $1.item.handle }
    }
}

extension DeskStore {
    package var roomReadIsComplete: Bool {
        guard let feed = held.value?.feed else { return false }
        return feed.integrity.isClean && !feed.integrity.trailingPartialLine && !feed.reduction.hasUnread
    }
}
