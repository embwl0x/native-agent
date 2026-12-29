import Foundation
// Blueprint: | `AnswerEdge.swift` | One exact answer over whole counts, the named terms behind it, the changes of verdict in order and the adjacent cases a reader can take in hand |

public final class AnswerEdge: Codable, Hashable, Sendable {
    public static func == (lhs: AnswerEdge, rhs: AnswerEdge) -> Bool { lhs.revision == rhs.revision }
    public func hash(into hasher: inout Hasher) { hasher.combine(revision) }

    public struct Crossing: Codable, Hashable, Sendable {
        let revision: String
        let lower: Int
        let forward: Bool
    }

    public struct Saved: Codable, Hashable, Sendable {
        public let edge: AnswerEdge
        private let reply: String

        public init?(edge: AnswerEdge, in text: String) {
            guard text == edge.words || text.hasSuffix("\n\n" + edge.words) else { return nil }
            self.edge = edge
            reply = SHA256Hex.of(utf8: text)
        }

        public func matches(_ text: String) -> Bool { reply == SHA256Hex.of(utf8: text) }
    }

    public struct Form: Codable, Hashable, Sendable {
        let varying: String
        let from: Int
        let through: Int
        let at: Int
        let step: Int?
        let tests: [Test]
    }

    struct Test: Codable, Hashable, Sendable {
        let name: String
        let unit: String
        let each: Int
        let eachLabel: String
        let fixed: [Term]

        func amount(_ n: Int) -> String {
            let sign = n < 0 ? "−" : ""
            if unit == "USD" { return sign + "$" + String(n.magnitude) }
            let label = n.magnitude == 1 && ["seats", "minutes", "pages", "dollars", "gigabytes"].contains(unit)
                ? String(unit.dropLast()) : unit
            return sign + String(n.magnitude) + (unit == "%" ? "%" : " " + label)
        }

        func margin(at count: Int, fixed total: Int) -> (value: Int, overflow: Bool) {
            let (product, multiplied) = each.multipliedReportingOverflow(by: count)
            let (value, added) = product.addingReportingOverflow(total)
            return (value, multiplied || added)
        }

        var title: String { name.prefix(1).uppercased() + String(name.dropFirst()) }

        func working() -> String {
            let terms = fixed.map { amount($0.value) + " " + $0.label }
            let rate = amount(each) + " per " + eachLabel
            return title + " (" + ([rate] + terms).joined(separator: ", ") + ")"
        }
    }

    struct Term: Codable, Hashable, Sendable {
        let label: String
        let value: Int

        init(from decoder: any Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            label = try pair.decode(String.self)
            value = try pair.decode(Int.self)
            guard pair.isAtEnd else { throw Invalid("each fixed term needs just [label, signed amount]") }
        }

        func encode(to encoder: any Encoder) throws {
            var pair = encoder.unkeyedContainer()
            try pair.encode(label)
            try pair.encode(value)
        }
    }

    private struct Invalid: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }

    let form: Form
    let sums: [Int]
    let changes: [Int]
    let switched: [Int: [Int]]
    let passing: ClosedRange<Int>?
    let revision: String
    var step: Int { form.step ?? 1 }

    public var labels: [String] {
        [form.varying] + form.tests.flatMap { [$0.name, $0.unit, $0.eachLabel] + $0.fixed.map(\.label) }
    }

    public convenience init(from decoder: any Decoder) throws { try self.init(Form(from: decoder)) }
    public func encode(to encoder: any Encoder) throws { try form.encode(to: encoder) }

    public init(_ form: Form) throws {
        let step = form.step ?? 1
        func exact(_ n: Int) -> Bool { n.magnitude <= 9_007_199_254_740_991 }
        guard [form.from, form.through, form.at, step].allSatisfy(exact),
              step > 0, form.from < form.through, (form.from...form.through).contains(form.at),
              (form.through - form.from) % step == 0, (form.at - form.from) % step == 0 else {
            throw Invalid("use whole counts from < through with at and both ends on the same positive step")
        }
        guard !form.tests.isEmpty, Set(form.tests.map(\.name)).count == form.tests.count else {
            throw Invalid("give each test a distinct name")
        }
        var lower = form.from, upper = form.through
        var sums = [Int](), switched = [Int: [Int]]()
        let overflow = Invalid("the signed terms or endpoint margins exceed exact integer arithmetic")
        for (index, test) in form.tests.enumerated() {
            var sum = 0
            guard exact(test.each) else { throw overflow }
            for term in test.fixed {
                let (total, failed) = sum.addingReportingOverflow(term.value)
                guard exact(term.value), !failed else { throw overflow }
                sum = total
            }
            sums.append(sum)
            let total = sum
            func holds(_ x: Int) throws -> Bool {
                let margin = test.margin(at: x, fixed: total)
                guard !margin.overflow else { throw overflow }
                return margin.value >= 0
            }
            let first = try holds(form.from), last = try holds(form.through)
            _ = try holds(form.at)
            if first == last {
                if !first { upper = form.from - 1 }
                continue
            }
            var left = form.from, right = form.through
            while right - left > step {
                let mid = left + ((right - left) / step / 2) * step
                if try holds(mid) == first { left = mid } else { right = mid }
            }
            switched[left, default: []].append(index)
            if first { upper = min(upper, left) } else { lower = max(lower, right) }
        }
        self.form = form
        self.sums = sums
        self.switched = switched
        changes = switched.keys.sorted()
        passing = lower <= upper ? lower...upper : nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        revision = try SHA256Hex.of(encoder.encode(form))
        let plain = CharacterSet.alphanumerics.union(.init(charactersIn: " %$€£¥'’-/"))
        guard labels.allSatisfy({ label in
            label.contains(where: { !$0.isWhitespace }) && label.utf8.count <= 160
                && label == label.trimmingCharacters(in: .whitespaces) && label.rangeOfCharacter(from: plain.inverted) == nil
        }) else { throw Invalid("use short plain labels and units, without formatting") }
        guard words.count <= InHand.wordsLimit else { throw Invalid("shorten the terms so the working fits after the answer") }
    }

    func quantity(_ count: Int) -> String { "\(count) " + form.varying }
    private var opening: String { "At " }
    var grip: NSRange { NSRange(location: opening.utf16.count, length: quantity(form.at).utf16.count) }

    private func margin(_ i: Int, _ x: Int) -> Int { form.tests[i].margin(at: x, fixed: sums[i]).value }

    private func outcome(_ x: Int) -> String {
        let failed = form.tests.indices.filter { margin($0, x) < 0 }
        return failed.isEmpty ? "all conditions hold" : failed.map { result($0, at: x) }.joined(separator: ", ")
    }

    private func result(_ i: Int, at x: Int) -> String {
        let test = form.tests[i], n = margin(i, x)
        if n < 0 { return String(test.amount(n).dropFirst()) + " short to " + test.name }
        return (n == 0 ? "just enough to " : "enough to ") + test.name + (n == 0 ? "" : " with " + test.amount(n) + " to spare")
    }

    private var working: String {
        form.tests.map { $0.working() }.joined(separator: " · ") + "."
    }

    public var words: String {
        let limits: String
        if let passing {
            let a = passing.lowerBound, b = passing.upperBound
            if a == b { limits = "Only \(quantity(a)) works." }
            else if a > form.from, b < form.through, form.tests.count == 2,
                    let first = switched[a - step]?.first, let last = switched[b]?.first {
                limits = "You need at least \(a) to \(form.tests[first].name) and at most \(b) to \(form.tests[last].name)."
            } else { limits = "The range that works is \(a) through \(quantity(b))." }
        } else { limits = "None fits." }
        let stride = step == 1 ? "" : " in steps of \(step)"
        let status = (passing?.contains(form.at) == true ? "" : "you’re ") + outcome(form.at)
        return opening + quantity(form.at) + ", " + status + ". " + limits
            + " I checked \(form.from) through \(form.through)\(stride). " + working
    }

    func reading(_ x: Int) -> String { quantity(x) + ", " + outcome(x) }

    func crossing(_ lower: Int, forward: Bool) -> Crossing {
        Crossing(revision: revision, lower: lower, forward: forward)
    }

    func contains(_ point: Crossing) -> Bool { point.revision == revision && switched[point.lower] != nil }

    func pair(_ point: Crossing, spoken: Bool = false) -> String {
        guard contains(point), let tests = switched[point.lower] else { return "" }
        let a = point.lower, b = a + step
        let name = tests.count == 1 ? form.tests[tests[0]].title : nil
        func side(_ x: Int) -> String {
            let otherMiss = passing?.contains(x) != true && tests.allSatisfy { margin($0, x) >= 0 }
            let results: String
            if name != nil {
                let i = tests[0], n = margin(i, x)
                if n < 0 { results = String(form.tests[i].amount(n).dropFirst()) + " short" }
                else { results = n == 0 ? "just enough" : form.tests[i].amount(n) + " to spare" }
            } else {
                results = tests.map { result($0, at: x) }.joined(separator: ", ")
            }
            return quantity(x) + ", " + results + (otherMiss ? ", but another condition fails" : "")
        }
        let title = name.map { $0 + (spoken ? ". " : " · ") } ?? ""
        return title + side(point.forward ? a : b) + (spoken ? ". Then " : " → ") + side(point.forward ? b : a)
    }

    func held(_ point: Crossing, message: String, block: String) -> InHand? {
        guard contains(point) else { return nil }
        let a = point.lower, b = a + step
        let counts = point.forward ? "\(a) → \(b)" : "\(b) → \(a)"
        let names = (switched[a] ?? []).map { i in
            let test = form.tests[i]
            let first = test.amount(margin(i, point.forward ? a : b))
            let last = test.amount(margin(i, point.forward ? b : a))
            return test.name + " " + first + " → " + last
        }.joined(separator: ", ")
        var held = InHand(.message, line: counts + " " + form.varying + " · " + names,
                          message: message, start: .init(block: block))
        held.crossing = point
        return held
    }

    func quote(_ point: Crossing) -> String { pair(point, spoken: true) + ". " + words }
}
