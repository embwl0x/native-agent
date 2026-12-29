import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `DeskStep+CausalWait.swift` | A declared wait, its alternatives, the first time due and what each watched Desk item or occurrence looked like at filing |

extension DeskStep {
    package struct CausalWait: Sendable, Equatable {
        package enum Trigger: Sendable, Equatable {
            case at(Date)
            case happening(Happening.Kind, subject: String)
            case desk(String)
            case row(DeskWaitRow)
            case first([Trigger])
            case settled(String)
            case signal(String)
            case news(String)

            package var choices: [Trigger] {
                if case .first(let all) = self { return all }
                return [self]
            }

            package var needsReview: Bool {
                switch self {
                case .first, .settled, .news, .signal: true
                default: false
                }
            }

            package var rows: [DeskWaitRow] {
                choices.compactMap { if case .row(let row) = $0 { row } else { nil } }
            }

            package var targets: [String] {
                choices.compactMap {
                    switch $0 {
                    case .desk(let id): id
                    case .settled(let id) where id.hasPrefix("desk_"): id
                    default: nil
                    }
                }
            }

            package var signals: [String] {
                choices.compactMap { if case .signal(let id) = $0 { id } else { nil } }
            }

            package var topics: [String] {
                choices.compactMap { if case .news(let words) = $0 { words } else { nil } }
            }

            package var time: Date? {
                switch self {
                case .at(let date): date
                case .first(let all): all.compactMap(\.time).min()
                default: nil
                }
            }

            package init?(_ value: JSONValue) {
                if let values = value.arrayValue {
                    guard values.count > 1, values.allSatisfy({ $0.objectValue != nil }) else { return nil }
                    let all = values.compactMap(Trigger.init)
                    guard all.count == values.count else { return nil }
                    self = .first(all)
                    return
                }
                guard let fields = value.objectValue, fields.count == 1 else { return nil }
                if let at = fields["at"]?.stringValue, let date = DeskClock.parseISO(at) {
                    self = .at(date)
                } else if let signal = fields["happening"]?.objectValue, signal.count == 2,
                          let name = signal["kind"]?.stringValue, let kind = Happening.Kind(rawValue: name),
                          let subject = Self.address(signal["subject"]) {
                    self = .happening(kind, subject: subject)
                } else if let handle = Self.address(fields["desk"]) {
                    self = .desk(handle)
                } else if let id = Self.address(fields["settled"]) {
                    self = .settled(id)
                } else if let name = Self.address(fields["signal"]) {
                    self = .signal(name)
                } else if let words = Self.address(fields["news"]) {
                    self = .news(words)
                } else if let row = DeskWaitRow(fields["row"]) {
                    self = .row(row)
                } else { return nil }
            }

            package static let forms = "a time, duration, event edge, contact, subject, id, {row:{kind,who?,about?}}, {happening:{kind,subject}} or a list for the first to arrive"

            package static func misfit(_ value: JSONValue) -> DeskWaitRow.Misfit? {
                guard let fields = value.objectValue, fields.count == 1, let given = fields["row"],
                      case .failure(let misfit) = DeskWaitRow.read(given) else { return nil }
                return .init(field: "row." + misfit.field, takes: misfit.takes)
            }

            private static func address(_ value: JSONValue?) -> String? {
                guard let text = value?.stringValue, !text.isEmpty, text.count <= 4096,
                      text == text.trimmingCharacters(in: .whitespacesAndNewlines), !text.contains("\u{0}") else { return nil }
                return text
            }

            package var json: JSONValue {
                switch self {
                case .at(let date): .object(["at": .string(DeskClock.nowISO(date))])
                case .happening(let kind, let subject): .object(["happening": .object(["kind": .string(kind.rawValue), "subject": .string(subject)])])
                case .desk(let handle): .object(["desk": .string(handle)])
                case .row(let row): .object(["row": row.json])
                case .first(let all): .array(all.map(\.json))
                case .settled(let id): .object(["settled": .string(id)])
                case .signal(let name): .object(["signal": .string(name)])
                case .news(let words): .object(["news": .string(words)])
                }
            }

            package var words: String {
                switch self {
                case .at(let date): "the time " + MyQueue.shown(date)
                case .happening(let kind, let subject): kind.rawValue + " happening " + subject
                case .desk(let handle): "a change to Desk item " + handle
                case .row(let row): row.words
                case .first(let all): all.map(\.words).joined(separator: " or ") + ", whichever comes first"
                case .settled(let id): "the end of " + id
                case .signal(let name): name
                case .news(let words): MyQueue.news(words)
                }
            }

            package var userWords: String? {
                guard rows.contains(where: { $0.userWords != nil }) else { return nil }
                let all = choices.map { if case .row(let row) = $0 { row.userWords ?? row.words } else { $0.words } }
                return all.joined(separator: " or ") + (all.count > 1 ? ", whichever comes first" : "")
            }

            package var arrivesOnce: Bool {
                switch self {
                case .at, .row, .first, .settled, .signal, .news: true
                case .happening, .desk: false
                }
            }
        }

        package var trigger: Trigger
        package var sources: [Int: SourceTime] = [:]
        package var baselines: [String: String] = [:]
        package var sourceTime: SourceTime? {
            guard let time = trigger.time, let index = trigger.choices.firstIndex(of: .at(time)) else { return nil }
            return sources[index]
        }

        func sameCauses(as other: Self) -> Bool {
            let left = trigger.choices, right = other.trigger.choices
            guard left.count == right.count else { return false }
            return left.indices.allSatisfy { index in
                if let source = sources[index], let next = other.sources[index] { return source.follows(next) }
                return sources[index] == other.sources[index] && left[index] == right[index]
            }
        }
        package var since: String
        package var sinceRow: Int64?
        package var baseline: String?

        package init(trigger: Trigger, since: String, baseline: String? = nil, sourceTime: SourceTime? = nil) {
            self.trigger = trigger
            self.since = since
            self.baseline = baseline
            sources[0] = sourceTime
        }

        init?(_ json: JSONValue) {
            guard let fields = json.objectValue, let value = fields["trigger"], let trigger = Trigger(value),
                  let since = fields["since"]?.stringValue, DeskClock.parseISO(since) != nil,
                  DeskJSON.optionalStringsAreValid(fields, keys: ["baseline"]) else { return nil }
            self.init(trigger: trigger, since: since, baseline: fields["baseline"]?.stringValue)
            if let names = fields["speakers"]?.objectValue { name { index, _ in names[String(index)]?.nonblankString } }
            if let saved = fields["sourceTime"] {
                guard case .at = trigger, let binding = SourceTime(saved) else { return nil }
                sources[0] = binding
            }
            if let saved = fields["sources"] {
                guard case .first(let all) = trigger, let map = saved.objectValue else { return nil }
                for (key, value) in map {
                    guard let index = Int(key), all.indices.contains(index), case .at = all[index],
                          let binding = SourceTime(value) else { return nil }
                    sources[index] = binding
                }
            }
            if let saved = fields["baselines"] {
                guard let map = saved.objectValue else { return nil }
                baselines = map.compactMapValues(\.stringValue)
                guard baselines.count == map.count else { return nil }
            }
        }

        package mutating func name(_ speaker: (Int, DeskWaitRow) throws -> String?) rethrows {
            var choices = trigger.choices
            for (index, choice) in choices.enumerated() {
                guard case .row(var row) = choice, let named = try speaker(index, row) else { continue }
                row.speakerName = named
                choices[index] = .row(row)
            }
            trigger = choices.count == 1 ? choices[0] : .first(choices)
        }

        var json: JSONValue {
            var fields: [String: JSONValue] = ["trigger": trigger.json, "since": .string(since)]
            let speakers = trigger.choices.enumerated().compactMap { index, choice -> (String, JSONValue)? in
                guard case .row(let row) = choice, let name = row.speakerName else { return nil }
                return (String(index), .string(name))
            }
            if !speakers.isEmpty { fields["speakers"] = .object(Dictionary(uniqueKeysWithValues: speakers)) }
            if case .first = trigger, !sources.isEmpty {
                fields["sources"] = .object(Dictionary(uniqueKeysWithValues: sources.map { (String($0.key), $0.value.json) }))
            } else if let sourceTime { fields["sourceTime"] = sourceTime.json }
            if !baselines.isEmpty { fields["baselines"] = .object(baselines.mapValues(JSONValue.string)) }
            if let baseline { fields["baseline"] = .string(baseline) }
            return .object(fields)
        }
    }
}
