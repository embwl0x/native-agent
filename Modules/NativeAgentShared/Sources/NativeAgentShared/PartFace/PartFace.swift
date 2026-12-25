import Foundation
import Synchronization
// Blueprint: | `PartFace.swift` | Shared page values, documents, typed forms, charts, canvases, compositions, views, columns and installed-phone notes; feed keys and catalog, the tone a face's line carries; a pane's snapshot naming the host it stands in while it is out of its conversation and the line it rests as; a call's `plain`, the body's mark that its catalog finds no authority in it, which call equality ignores; a row's control, read and ask and a section's block are each kept once and shared (`SharedValue`); the face a snapshot draws, its keyed levers riding the rows they name, worked out once (`FaceOnce`) |

public enum PartCallResult<Value: Codable & Sendable>: Codable, Sendable {
    case success(Value)
    case failure(PartCallError)
    private enum CodingKeys: String, CodingKey { case ok, value, error }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if try fields.decode(Bool.self, forKey: .ok) {
            self = .success(try fields.decode(Value.self, forKey: .value))
        } else { self = .failure(try fields.decode(PartCallError.self, forKey: .error)) }
    }
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .success(let value):
            try fields.encode(true, forKey: .ok); try fields.encode(value, forKey: .value)
        case .failure(let error):
            try fields.encode(false, forKey: .ok); try fields.encode(error, forKey: .error)
        }
    }
}

public struct PartCallError: Error, Codable, Sendable, Equatable, LocalizedError {
    public let code: String
    public let message: String
    public init(code: String, message: String) { self.code = code; self.message = message }
    public var errorDescription: String? { message }
}

public struct PartFace: Codable, Sendable, Equatable {
    static func stepStatus(_ step: TurnFace.Step) -> (value: String, tone: Tone) {
        switch (step.isRunning, step.disposition, step.outcome) {
        case (true, _, _): ("Running", .live)
        case (false, .withdrawnBeforeStart, _): ("Withdrawn before start · no effect", .quiet)
        case (false, .stoppedBeforeStart, _): ("Stopped before start · no effect", .quiet)
        case (false, .effectsUnconfirmed, _): ("Outcome unconfirmed", .attention)
        case (false, .stopped, _): ("Stopped", .quiet)
        case (false, .failedWithoutEffect, _): ("Failed · nothing changed", .failed)
        case (false, .landed, _): ("Done", .done)
        case (false, .noEffect, _): ("Nothing changed", .quiet)
        case (false, .effectRecorded, _): ("At least one change took effect", .attention)
        case (false, nil, .ok): ("Completed", .done)
        case (false, nil, .refused): ("Refused", .attention)
        case (false, nil, .failed): ("Failed", .failed)
        case (false, nil, nil): ("Outcome unconfirmed", .attention)
        }
    }

    public static func turnSteps(_ steps: [TurnFace.Step]) -> Self {
        let rows: [Row] = steps.map { step in
            let (value, tone) = stepStatus(step)
            return .init(id: step.id, title: step.title ?? step.text, value: value, tone: tone, open: step.link)
        }
        return Self(sections: [.init(id: "steps", style: .note, rows: rows)])
    }

    public enum Style: String, Codable, Sendable {
        case list, timeline, flow, values, note, waiting
    }

    public enum Tone: String, Codable, Sendable {
        case plain, quiet, attention, failed, done, live
    }

    public indirect enum Value: Codable, Sendable, Equatable {
        case string(String), int(Int64), double(Double), bool(Bool), null
        case array([Value]), object([String: Value])

        public var stringValue: String? {
            if case .string(let value) = self { value } else { nil }
        }

        public var doubleValue: Double? {
            switch self {
            case .int(let value): Double(value)
            case .double(let value): value
            default: nil
            }
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() { self = .null }
            else if let value = try? container.decode(String.self) { self = .string(value) }
            else if let value = try? container.decode(Bool.self) { self = .bool(value) }
            else if let value = try? container.decode(Int64.self) { self = .int(value) }
            else if let value = try? container.decode(Double.self) { self = .double(value) }
            else if let value = try? container.decode([Value].self) { self = .array(value) }
            else { self = .object(try container.decode([String: Value].self)) }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .string(let value): try container.encode(value)
            case .int(let value): try container.encode(value)
            case .double(let value): try container.encode(value)
            case .bool(let value): try container.encode(value)
            case .null: try container.encodeNil()
            case .array(let value): try container.encode(value)
            case .object(let value): try container.encode(value)
            }
        }

        public var text: String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else { return "null" }
            return text
        }
    }

    public struct Call: Codable, Sendable, Equatable {
        public let action: String
        public let args: [String: Value]
        public var plain: Bool?
        public var looks: Bool?
        public var grants: Bool?
        public init(_ action: String, _ args: [String: Value] = [:]) { self.action = action; self.args = args }
        public static func == (lhs: Self, rhs: Self) -> Bool { lhs.action == rhs.action && lhs.args == rhs.args }
        public func setting(_ value: Value) -> Self {
            Self(action, args.merging(["value": value]) { _, new in new })
        }
        public var text: String { args.isEmpty ? action : action + " " + Value.object(args).text }

        public func sets(row: String) -> Bool {
            (action == "pane.set" || action.hasPrefix("authored.")) && args["pane_row"] == .string(row)
        }
    }

    public struct Action: Codable, Sendable, Equatable, Identifiable {
        public enum Role: String, Codable, Sendable {
            case plain, primary, destructive
        }
        public let id: String
        public let label: String
        public let role: Role?
        public let doors: [String]?
        public let call: Call?
        public let open: String?
        public let unavailable: String?
        public let aside: Bool?
        public let confirm: String?
        public init(id: String, label: String, role: Role? = nil, doors: [String]? = nil, call: Call? = nil, open: String? = nil,
                    unavailable: String? = nil, aside: Bool? = nil, confirm: String? = nil) {
            self.id = id; self.label = label; self.role = role; self.doors = doors; self.call = call; self.open = open
            self.unavailable = unavailable; self.aside = aside; self.confirm = confirm
        }
        public func runs(from door: String) -> Bool {
            guard let doors else { return true }
            return doors.contains(door)
        }
        public var doorWords: String? {
            guard let doors else { return nil }
            return doors.map { door -> String in door.prefix(1).uppercased() + String(door.dropFirst()) }.joined(separator: " or ")
        }
    }

    public struct Control: Codable, Sendable, Equatable {
        public struct Number: Codable, Sendable, Equatable {
            struct SliderScale {
                let range: ClosedRange<Double>
                let step: Double?

                init?(min: Double?, max: Double?, step: Double?) {
                    guard let min, let max, min.isFinite, max.isFinite, min < max else { return nil }
                    range = min...max
                    self.step = step.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                }

                var digits: Int {
                    guard let step else {
                        let wanted = (-log10((range.upperBound - range.lowerBound) / 1000)).rounded(.up)
                        return wanted.isFinite ? Int(Swift.min(Swift.max(wanted, 0), 6)) : 0
                    }
                    var digits = 0
                    while digits < 6 {
                        let scaled = step * pow(10, Double(digits))
                        if abs(scaled - scaled.rounded()) < 1e-9 * Swift.max(1, abs(scaled)) { break }
                        digits += 1
                    }
                    return digits
                }

                func landed(_ moved: Double) -> Double {
                    let low = range.lowerBound, high = range.upperBound, scale = pow(10, Double(digits))
                    guard moved > low else { return low }
                    guard let step else { return Swift.min(Swift.max((Swift.min(moved, high) * scale).rounded() / scale, low), high) }
                    let most = ((high - low) / step + 1e-9).rounded(.down)
                    let target = low + Swift.min(((moved - low) / step).rounded(), most) * step, tidy = (target * scale).rounded() / scale
                    return Swift.min(abs(tidy - target) <= 1e-9 * Swift.max(1, abs(target)) ? tidy : target, high)
                }
            }

            public let value: Double
            public let min: Double?
            public let max: Double?
            public let step: Double?
            var sliderScale: SliderScale? { .init(min: min, max: max, step: step) }
            public init(value: Double, min: Double? = nil, max: Double? = nil, step: Double? = nil) {
                self.value = value; self.min = min; self.max = max; self.step = step
            }

            static func accepts(_ value: Double, min: Double?, max: Double?) -> Bool {
                value.isFinite && min.map { value >= $0 } != false && max.map { value <= $0 } != false
            }

            public func takes(_ value: Double) -> Bool {
                guard Self.accepts(value, min: min, max: max) else { return false }
                guard let step, step > 0 else { return true }
                let steps = (value - (min ?? 0)) / step
                return abs(steps - steps.rounded()) <= 1e-9 * Swift.max(1, abs(steps))
            }

            public var moves: Bool { sliderScale.map { $0.landed(.infinity) > $0.range.lowerBound } ?? false }
        }
        public struct Option: Codable, Sendable, Equatable, Identifiable {
            public let id: String
            public let label: String
            public let path: [String]?
            public let confirm: String?
            public init(id: String, label: String, path: [String]? = nil, confirm: String? = nil) {
                self.id = id; self.label = label; self.path = path; self.confirm = confirm
            }
        }
        public let on: Bool?
        public let options: [Option]?
        public let selected: String?
        public let confirm: String?
        public let text: String?
        public let placeholder: String?
        public var call: Call?
        public let number: Number?
        public let date: String?
        public static func toggle(_ on: Bool, confirm: String? = nil, call: Call? = nil) -> Control {
            Control(on: on, options: nil, selected: nil, confirm: confirm, call: call)
        }
        public static func choice(_ options: [Option], selected: String?, confirm: String? = nil, call: Call? = nil) -> Control {
            Control(on: nil, options: options, selected: selected, confirm: confirm, call: call)
        }
        public static func field(_ text: String, placeholder: String? = nil, confirm: String? = nil, call: Call? = nil) -> Control {
            Control(on: nil, options: nil, selected: nil, confirm: confirm, text: text, placeholder: placeholder, call: call)
        }
        public init(on: Bool? = nil, options: [Option]? = nil, selected: String? = nil, confirm: String? = nil,
                    text: String? = nil, placeholder: String? = nil, call: Call? = nil, number: Number? = nil, date: String? = nil) {
            self.on = on; self.options = options; self.selected = selected; self.confirm = confirm
            self.text = text; self.placeholder = placeholder; self.call = call
            self.number = number; self.date = date
        }
        public func question(_ value: String) -> String? {
            let question = options?.first { $0.id == value }?.confirm ?? confirm
            return question?.isEmpty == false ? question : nil
        }
        public func settingCall(_ value: String) -> Call? {
            guard let call else { return nil }
            let typed: Value
            if on != nil {
                guard value == "on" || value == "off" else { return nil }
                typed = .bool(value == "on")
            } else if let options {
                guard options.contains(where: { $0.id == value }) else { return nil }
                typed = .string(value)
            } else if text != nil {
                typed = .string(value)
            } else if let number {
                guard let amount = Double(value),
                      Number.accepts(amount, min: number.min, max: number.max) else { return nil }
                typed = .double(amount)
            } else if date != nil {
                do { _ = try Date.ISO8601FormatStyle().parse(value) }
                catch { return nil }
                typed = .string(value)
            } else { return nil }
            return call.setting(typed)
        }
    }

    public struct Row: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var detail: String?
        public var value: String?
        public let at: String?
        public let symbol: String?
        public var tone: Tone?
        public var open: String?
        public var actions: [Action]?
        public var control: Control? { get { sharedControl?.value } set { sharedControl = newValue.map { SharedValue($0) } } }
        private var sharedControl: SharedValue<Control>?
        public var rows: [Row]?
        public var inline: Bool?
        public var expands: Bool?
        public var read: Call? { get { sharedRead?.value } set { sharedRead = newValue.map { SharedValue($0) } } }
        private var sharedRead: SharedValue<Call>?
        public var running: Bool?
        public struct Meter: Codable, Sendable, Equatable {
            public let value: Double
            public let max: Double
            public let start: Double?
            public init(value: Double, max: Double, start: Double? = nil) { self.value = value; self.max = max; self.start = start }
        }
        public var meter: Meter?
        public var ask: Ask? { get { sharedAsk?.value } set { sharedAsk = newValue.map { SharedValue($0) } } }
        private var sharedAsk: SharedValue<Ask>?
        public var about: String?
        public var named: [Named]?
        public var onlyMarks: Bool?
        private enum CodingKeys: String, CodingKey {
            case id, title, detail, value, at, symbol, tone, open, actions, rows, inline, expands, running, meter, about, named, onlyMarks
            case sharedControl = "control", sharedRead = "read", sharedAsk = "ask"
        }
        public init(id: String, title: String, detail: String? = nil, value: String? = nil, at: String? = nil, symbol: String? = nil,
                    tone: Tone? = nil, open: String? = nil, actions: [Action]? = nil, control: Control? = nil,
                    rows: [Row]? = nil, inline: Bool? = nil, expands: Bool? = nil, read: Call? = nil, running: Bool? = nil, meter: Meter? = nil) {
            (self.id, self.title, self.detail, self.value, self.at) = (id, title, detail, value, at)
            (self.symbol, self.tone, self.open, self.actions) = (symbol, tone, open, actions)
            self.rows = rows; self.inline = inline; self.expands = expands; self.running = running; self.meter = meter
            sharedControl = control.map { SharedValue($0) }
            sharedRead = read.map { SharedValue($0) }
        }
        public var group: [Row] { inline == true ? rows ?? [] : [] }
        public var beneath: [Row] { inline == true ? (rows ?? []).flatMap { $0.rows ?? [] } : rows ?? [] }
        public var holdsBeneath: Bool { inline == true ? group.contains { $0.rows?.isEmpty == false } : rows != nil }
        public var unfolds: Bool { holdsBeneath || expands == true }
        public var lineRows: [Row] { [self] + beneath.flatMap(\.lineRows) }
        func containsRow(where matches: (Row) -> Bool) -> Bool {
            matches(self) || rows?.contains { $0.containsRow(where: matches) } == true
        }
        public var descendants: [Row] { [self] + (rows ?? []).flatMap(\.descendants) }
    }

    public struct FormField: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let label: String
        public let kind: String
        public let value: Value?
        public let placeholder: String?
        public let required: Bool?
        public let options: [Control.Option]?
        public let min: Double?
        public let max: Double?
        public let step: Double?
        var sliderScale: Control.Number.SliderScale? { .init(min: min, max: max, step: step) }
        public init(id: String, label: String, kind: String = "line", value: Value? = nil, placeholder: String? = nil,
                    required: Bool? = nil, options: [Control.Option]? = nil, min: Double? = nil, max: Double? = nil, step: Double? = nil) {
            self.id = id; self.label = label; self.kind = kind; self.value = value; self.placeholder = placeholder
            self.required = required; self.options = options; self.min = min; self.max = max; self.step = step
        }

        public func issue(for value: Value?) -> String? {
            guard ["line", "lines", "choice", "switch", "number", "date"].contains(kind) else {
                return kind == "secret" ? "\(label) requires its protected entry owner." : "\(label) has no supported \(kind) value."
            }
            guard let value, value != .null else { return required == true ? "\(label) is required." : nil }
            switch (kind, value) {
            case ("line", .string(let text)), ("lines", .string(let text)):
                return required == true && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\(label) is required." : nil
            case ("choice", .string(let selected)):
                return options?.contains(where: { $0.id == selected }) == true ? nil : "Choose an offered \(label.lowercased())."
            case ("switch", .bool): return nil
            case ("number", .int(let value)): return numberIssue(Double(value))
            case ("number", .double(let value)): return numberIssue(value)
            case ("date", .string(let value)):
                do { _ = try Date.ISO8601FormatStyle().parse(value); return nil }
                catch { return "\(label) must be an ISO 8601 date." }
            default: return "\(label) has no supported \(kind) value."
            }
        }

        private func numberIssue(_ value: Double) -> String? {
            guard Control.Number.accepts(value, min: min, max: max) else {
                return "\(label) must be a finite number within its bounds."
            }
            return nil
        }
    }

    public struct Block: Codable, Sendable, Equatable {
        public let kind: String
        public let key: String
        public var text: String?
        public let format: String?
        public let language: String?
        public let copy: Bool?
        public var read: Call?
        public var revision: String?
        public let leaf: String?
        public let ref: String?
        public let alt: String?
        public let ids: [String]?
        public let cards: [String: Value]?
        public let choices: [[String: Value]]?
        public let fields: [FormField]?
        public var submit: [Action]?
        public let protected: Bool?
        public let receiver: String?
        public var secretSet: Bool?
        public var secretPage: String?
        public let doors: [String]?
        public var chart: Chart?
        public var canvas: Canvas?
        public var stat: Stat?
        public var gauge: Gauge?
        public var table: StatusTable?
        public var timeline: Timeline?
        public var view: Viewport?
        public var unresolved: [String]?
        public var about: String?
        public init(kind: String = "document", key: String, text: String? = nil, format: String? = nil,
                    language: String? = nil, copy: Bool? = nil, read: Call? = nil, revision: String? = nil,
                    leaf: String? = nil, ref: String? = nil, alt: String? = nil,
                    fields: [FormField]? = nil, submit: [Action]? = nil, protected: Bool? = nil,
                    receiver: String? = nil, doors: [String]? = nil, cards: [String: Value]? = nil, choices: [[String: Value]]? = nil,
                    ids: [String]? = nil, chart: Chart? = nil, canvas: Canvas? = nil, stat: Stat? = nil, gauge: Gauge? = nil,
                    table: StatusTable? = nil, timeline: Timeline? = nil, view: Viewport? = nil) {
            self.kind = kind; self.key = key; self.text = text; self.format = format
            self.language = language; self.copy = copy; self.read = read; self.revision = revision
            self.leaf = leaf; self.ref = ref; self.alt = alt
            self.fields = fields; self.submit = submit; self.protected = protected; self.doors = doors
            self.receiver = receiver
            self.cards = cards
            self.choices = choices
            self.ids = ids
            self.chart = chart
            self.canvas = canvas
            self.stat = stat; self.gauge = gauge; self.table = table; self.timeline = timeline; self.view = view
        }
        public static let made = "made"
        public var isMade: Bool { kind == "leaf" && leaf == Self.made }
        public var leafWords: String? { alt ?? (isMade ? "The newest things I made, as pictures. They all hang in Make on the Mac." : nil) }
        public var isTableSlice: Bool { kind == "leaf" && leaf == "table_slice" && ref == BoardDocument.tableRef }
        public var isStandingTable: Bool {
            kind == "leaf" && leaf == BoardDocument.type && ref == BoardDocument.tableRef && key == "piece:" + BoardDocument.tableRef
        }
        public static func isTableSliceID(_ id: String) -> Bool {
            !id.isEmpty && id.utf8.count <= 40 && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
            }
        }
        public func formIssues(values: [String: Value]) -> [String: String] {
            var issues: [String: String] = [:]
            let fields = fields ?? []
            let ids = Set(fields.map(\.id))
            for key in values.keys where !ids.contains(key) { issues[key] = "This form has no field named \(key)." }
            for field in fields { if let issue = field.issue(for: values[field.id]) { issues[field.id] = issue } }
            return issues
        }
        public static let inlineByteLimit = 16 * 1024
        public static let phoneUpdateNote = "Update NativeAgent on this iPhone to see this."
        #if os(macOS)
        public static let updateNote = "Update NativeAgent on this Mac to see this."
        #else
        public static let updateNote = phoneUpdateNote
        #endif
    }

    public struct More: Codable, Sendable, Equatable {
        public let next: String
        public let total: Int?
        public let revision: String?
        public var read: Call?
        public let follows: Bool?
        public init(next: String, total: Int? = nil, revision: String? = nil, read: Call? = nil, follows: Bool? = nil) {
            self.next = next; self.total = total; self.revision = revision; self.read = read; self.follows = follows
        }
    }

    public struct Detail: Codable, Sendable, Equatable {
        public let of: String
        public init(of: String) { self.of = of }
    }

    public struct Section: Codable, Sendable, Equatable, Identifiable {
        private static let continuationNote = "More rows are available on your Mac."
        public var allRows: [Row] { rows.flatMap(\.descendants) }
        func containsRow(where matches: (Row) -> Bool) -> Bool { rows.contains { $0.containsRow(where: matches) } }
        public var id: String
        public internal(set) var title: String?
        public let foldContext: String?
        public let style: Style?
        public var footer: String?
        public var rows: [Row]
        public var block: Block? { get { sharedBlock?.value } set { sharedBlock = newValue.map { SharedValue($0) } } }
        private var sharedBlock: SharedValue<Block>?
        public var more: More?
        public var filter: String?
        public var revision: String?
        public let filled: Bool?
        public var folded: Bool?
        public var beside: String?
        public var span: Int?
        public var named: [Named]?
        public var tools: Bool?
        public init(id: String, title: String? = nil, style: Style? = nil, footer: String? = nil, rows: [Row], folded: Bool? = nil,
                    block: Block? = nil, more: More? = nil, filter: String? = nil, revision: String? = nil, beside: String? = nil,
                    filled: Bool? = nil, foldContext: String? = nil, span: Int? = nil, tools: Bool? = nil) {
            self.id = id; self.title = title; self.style = style; self.footer = footer; self.rows = rows; self.folded = folded
            sharedBlock = block.map { SharedValue($0) }
            self.more = more; self.filter = filter; self.revision = revision; self.beside = beside
            self.filled = filled
            self.foldContext = foldContext
            self.span = span
            self.tools = tools
        }

        private enum CodingKeys: String, CodingKey {
            case id, title, foldContext, style, footer, rows, folded, block, more, filter, revision, beside, filled, span, tools, named
        }
        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            title = try fields.decodeIfPresent(String.self, forKey: .title)
            foldContext = try fields.decodeIfPresent(String.self, forKey: .foldContext)
            style = try fields.decodeIfPresent(Style.self, forKey: .style)
            filled = try fields.decodeIfPresent(Bool.self, forKey: .filled)
            let wireFooter = try fields.decodeIfPresent(String.self, forKey: .footer)
            folded = try fields.decodeIfPresent(Bool.self, forKey: .folded)
            beside = try fields.decodeIfPresent(String.self, forKey: .beside)
            span = try fields.decodeIfPresent(Int.self, forKey: .span)
            named = try fields.decodeIfPresent([Named].self, forKey: .named)
            tools = try fields.decodeIfPresent(Bool.self, forKey: .tools)
            sharedBlock = try fields.decodeIfPresent(SharedValue<Block>.self, forKey: .block)
            more = try fields.decodeIfPresent(More.self, forKey: .more)
            if more != nil, wireFooter == Self.continuationNote { footer = nil }
            else if more != nil, let wireFooter, wireFooter.hasSuffix("\n" + Self.continuationNote) {
                footer = String(wireFooter.dropLast(Self.continuationNote.count + 1))
            } else { footer = wireFooter }
            filter = try fields.decodeIfPresent(String.self, forKey: .filter)
            revision = try fields.decodeIfPresent(String.self, forKey: .revision)
            if sharedBlock != nil { rows = [.init(id: "document-note", title: Block.updateNote, tone: .quiet)] }
            else { rows = try fields.decode([Row].self, forKey: .rows) }
        }

        public func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(id, forKey: .id)
            try fields.encodeIfPresent(title, forKey: .title)
            try fields.encodeIfPresent(foldContext, forKey: .foldContext)
            try fields.encodeIfPresent(style, forKey: .style)
            try fields.encodeIfPresent(filled, forKey: .filled)
            let wireFooter = more == nil ? footer : footer.map { $0 + "\n" + Self.continuationNote } ?? Self.continuationNote
            try fields.encodeIfPresent(wireFooter, forKey: .footer)
            try fields.encodeIfPresent(folded, forKey: .folded)
            try fields.encodeIfPresent(beside, forKey: .beside)
            try fields.encodeIfPresent(span, forKey: .span)
            try fields.encodeIfPresent(named, forKey: .named)
            try fields.encodeIfPresent(tools, forKey: .tools)
            try fields.encodeIfPresent(sharedBlock, forKey: .block)
            try fields.encodeIfPresent(more, forKey: .more)
            try fields.encodeIfPresent(filter, forKey: .filter)
            try fields.encodeIfPresent(revision, forKey: .revision)
            let wireRows = block == nil ? rows : [.init(id: "document-note", title: Block.phoneUpdateNote, tone: .quiet)]
            try fields.encode(wireRows, forKey: .rows)
        }

        public func drawn(on door: String) -> Section {
            func draw(_ row: Row) -> Row? {
                var drawn = row
                drawn.rows = row.rows.map { $0.compactMap(draw) }
                if row.rows?.isEmpty == false, drawn.rows?.isEmpty == true, row.actions == nil, row.open == nil, row.control == nil,
                   row.expands != true { return nil }
                if let actions = row.actions, actions.contains(where: { !$0.runs(from: door) }) {
                    let kept = actions.compactMap { action -> Action? in
                        if action.runs(from: door) { return action }
                        guard action.aside != true, let doors = action.doorWords else { return nil }
                        return Action(id: action.id, label: action.label, role: action.role, doors: action.doors, call: action.call,
                                      open: action.open, unavailable: action.unavailable ?? "Runs on your " + doors, aside: action.aside)
                    }
                    if kept.isEmpty, row.open == nil, row.control == nil, drawn.rows?.isEmpty != false, row.expands != true { return nil }
                    drawn.actions = kept
                }
                return drawn
            }
            var drawn = self
            drawn.rows = rows.compactMap(draw)
            if var block = block, block.kind == "form" {
                if let doors = block.doors, !doors.contains(door) {
                    drawn.block = Block(kind: "form", key: block.key, protected: block.protected, doors: block.doors)
                } else {
                    block.submit = block.submit?.filter { $0.runs(from: door) }
                    drawn.block = block
                }
            }
            return drawn
        }
    }

    public struct Opened: Codable, Sendable, Equatable {
        public let link: String
        public let title: String
        public init(link: String, title: String) { self.link = link; self.title = title }
    }

    public let title: String?
    public let line: String?
    public var tone: Tone?
    public var sections: [Section]
    public var detail: Detail?
    public var opened: Opened?
    public var columns: Int?
    public var named: [Named]?
    public var allRows: [Row] { sections.flatMap(\.allRows) }
    public init(title: String? = nil, line: String? = nil, tone: Tone? = nil, sections: [Section], detail: Detail? = nil, opened: Opened? = nil,
                columns: Int? = nil) {
        self.title = title; self.line = line; self.tone = tone; self.sections = sections; self.detail = detail; self.opened = opened
        self.columns = columns
    }
}

public struct PageTitleFace: FaceValue {
    public let title: String?
    public init(title: String?) { self.title = title }
}

public struct PartFaceSnapshot: FaceValue {
    public enum Status: String, Codable, Sendable { case ready, unavailable, failed }
    public let part: String
    public let version: String?
    public var sourceEpoch: UInt64
    public let status: Status
    public let face: PartFace?
    public let error: PartCallError?
    public let owed: Bool
    public let levers: [PartFace.Section]?
    public let keyLevers: [PartFace.Section]?
    public let presentingTurn: String?
    public let leaving: Bool?
    public let glass: GlassLook?
    public let host: ViewHost?
    public let line: ViewLine?
    public var pageRevision: String?
    public var readingSources: [String: [String]] = [:]
    private enum CodingKeys: String, CodingKey {
        case part, version, sourceEpoch, status, face, error, owed, levers, keyLevers, presentingTurn, leaving, glass, host, line, pageRevision
    }
    public init(part: String, version: String?, sourceEpoch: UInt64, status: Status, face: PartFace?, error: PartCallError?, owed: Bool,
                levers: [PartFace.Section]? = nil, keyLevers: [PartFace.Section]? = nil, pageRevision: String? = nil,
                presentingTurn: String? = nil, leaving: Bool? = nil, glass: GlassLook? = nil,
                host: ViewHost? = nil, line: ViewLine? = nil) {
        self.part = part; self.version = version; self.sourceEpoch = sourceEpoch
        self.status = status; self.face = face; self.error = error; self.owed = owed; self.levers = levers; self.keyLevers = keyLevers
        self.pageRevision = pageRevision
        self.presentingTurn = presentingTurn
        self.leaving = leaving
        self.glass = glass
        self.host = host
        self.line = line
    }

    public func sources(in sections: [PartFace.Section]) -> [String] {
        guard !readingSources.isEmpty else { return [] }
        let keys = sections.flatMap { section -> [String] in
            if let block = section.block {
                return block.text?.isEmpty == false || block.alt?.isEmpty == false || block.chart != nil || block.canvas != nil ? [block.key] : []
            }
            return section.folded == true ? [] : section.allRows.map(\.id)
        }
        return Array(Set(keys.flatMap { readingSources[$0] ?? [] })).sorted()
    }

    public func changes(since held: PartFaceSnapshot?) -> String {
        guard let held else { return part + ":new" }
        var names: [String] = []
        if held.status != status { names.append("status") }
        if held.face != face {
            let before = held.face?.allRows ?? [], now = face?.allRows ?? []
            let earlier = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let moved = now.filter { earlier[$0.id] != $0 }.count + max(0, before.count - now.count)
            names.append("face(\(moved)/\(now.count))")
        }
        if held.levers != levers { names.append("levers") }
        if held.keyLevers != keyLevers { names.append("keyLevers") }
        if held.owed != owed { names.append("owed") }
        if held.error != error { names.append("error") }
        if held.readingSources != readingSources { names.append("sources") }
        if held.presentingTurn != presentingTurn { names.append("turn") }
        if held.glass != glass { names.append("glass") }
        if held.leaving != leaving { names.append("leaving") }
        if held.host != host { names.append("host") }
        if held.line != line { names.append("line") }
        if held.version != version { names.append("version") }
        if held.sourceEpoch != sourceEpoch { names.append("epoch") }
        return part + ":" + (names.isEmpty ? "revision" : names.joined(separator: ","))
    }

    private let once = FaceOnce()
    public var drawnFace: PartFace? { once.face(riding) }

    private func riding() -> PartFace? {
        guard status == .ready, let face else { return nil }
        let stemRows = (keyLevers ?? []).flatMap(\.allRows)
        guard !stemRows.isEmpty else { return face }
        let riding = Dictionary(stemRows.map { ($0.id, $0.actions ?? []) }, uniquingKeysWith: +)
        let leading = Dictionary(stemRows.compactMap { row in row.open.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let subjects = Dictionary(stemRows.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let drawn = Set(face.allRows.map(\.id))
        func ridingRow(_ row: PartFace.Row) -> PartFace.Row {
            var result = row
            result.rows = row.rows.map { $0.map(ridingRow) }
            result.open = row.open ?? leading[row.id]
            guard let levers = riding[row.id], !levers.isEmpty else { return result }
            let named = subjects[row.id].flatMap { $0 == row.title ? nil : $0 }
            result.actions = (row.actions ?? []) + levers.map { lever in
                named.map { PartFace.Action(id: lever.id, label: lever.label + " \u{201C}" + $0 + "\u{201D}", role: lever.role,
                    doors: lever.doors, call: lever.call, open: lever.open, unavailable: lever.unavailable, aside: lever.aside, confirm: lever.confirm) } ?? lever
            }
            return result
        }
        var sections = face.sections.map { section in
            var drawn = section
            drawn.rows = section.rows.map(ridingRow)
            return drawn
        }
        sections += (keyLevers ?? []).compactMap { section in
            func missingRows(_ rows: [PartFace.Row]) -> [PartFace.Row] {
                rows.flatMap { row in
                    if !drawn.contains(row.id) { return [row] }
                    return missingRows(row.rows ?? [])
                }
            }
            let missing = missingRows(section.rows)
            guard !missing.isEmpty else { return nil }
            var drawn = section
            drawn.id = "stem:" + section.id
            drawn.rows = missing
            drawn.folded = true
            drawn.footer = nil
            return drawn
        }
        var drawnFace = face
        drawnFace.sections = sections
        return drawnFace
    }
}

private final class FaceOnce: Sendable, Equatable {
    private let made = Mutex<PartFace??>(nil)

    func face(_ make: () -> PartFace?) -> PartFace? {
        if let made = made.withLock({ $0 }) { return made }
        let face = make()
        made.withLock { $0 = .some(face) }
        return face
    }

    static func == (lhs: FaceOnce, rhs: FaceOnce) -> Bool { true }
}

public enum PageFaceKey {
    public static func item(_ page: String, _ item: String) -> FaceKey { .page(page + "/" + item) }
    public static let catalog = FaceKey.page("catalog/own-pages")
    public static func copy(_ key: String) -> FaceKey { .page("copy/" + key) }
    private static let stepsOfTurn = "turn-steps/"
    public static func turnSteps(_ session: String) -> String { stepsOfTurn + session }
    static func turnStepsSession(_ page: String) -> String? {
        page.hasPrefix(stepsOfTurn) ? String(page.dropFirst(stepsOfTurn.count)) : nil
    }
    public static let panes = "pane/"
    public static let shelf = "make"
    public static func pane(_ session: String, _ id: String) -> String { panes + session + "/" + id }
    public static func paneParts(_ page: String) -> (session: String, id: String)? {
        guard page.hasPrefix(panes) else { return nil }
        let rest = page.dropFirst(panes.count)
        guard let cut = rest.lastIndex(of: "/") else { return nil }
        let session = String(rest[..<cut]), id = String(rest[rest.index(after: cut)...])
        return session.isEmpty || id.isEmpty ? nil : (session, id)
    }
    public static func shelved(_ page: String) -> String? {
        paneParts(page).flatMap { $0.session == shelf ? $0.id : nil }
    }
    public static let madeList = "made", madeLinks = "page:desk/made"
    public static func made(_ ref: String, version: Int? = nil) -> String { "made:" + ref + (version.map { "/\($0)" } ?? "") }
    public static func madeLink(_ ref: String, version: Int? = nil) -> String { "page:desk/" + made(ref, version: version) }
    public static func madeRef(_ item: String) -> String? { madeParts(item)?.ref }
    public static func madeVersion(_ item: String) -> Int? { madeParts(item)?.version }
    private static func madeParts(_ item: String) -> (ref: String, version: Int?)? {
        let parts = item.hasPrefix("made:") ? item.dropFirst(5).split(separator: "/", omittingEmptySubsequences: false).map(String.init) : []
        switch parts.count {
        case 1 where !parts[0].isEmpty: return (parts[0], nil)
        case 2 where !parts[0].isEmpty: return Int(parts[1]).map { (parts[0], $0) }
        default: return nil
        }
    }
}

public struct PartFaceCatalog: FaceValue {
    public enum Claim: Sendable, Equatable, Codable {
        case success(String)
        case failure(PartCallError)
    }
    public let claims: [String: Claim]
    public let failure: PartCallError?
    public init(claims: [String: Claim], failure: PartCallError? = nil) { self.claims = claims; self.failure = failure }
}
