import Foundation
// Blueprint: | `FaceCanvasScene.swift` | A canvas redrawn with a new packet glides: items matched by id, or by index and kind, spring from their old state to the new, a changed number in a text rolls, other paint and text cross-fade, new items fade in and removed ones out; a settled scene splits into runs in drawing order, each still or moving (an item moves when it or anything in it has a motion that moves; one that blends moves with everything under it when anything there moves, so a blend always sees its whole backdrop in one drawing) |

enum FaceCanvasScene {
    typealias Item = PartFace.Canvas.Item

    struct Glide: Equatable {
        static let response = 0.35
        static let settle = 0.6

        let from: [Item]
        let to: [Item]
        let start: Date

        static func held(_ items: [Item]) -> Self { Self(from: items, to: items, start: .distantPast) }

        func marks(at now: Date) -> [Mark] {
            done(at: now) ? FaceCanvasScene.marks(to) : FaceCanvasScene.marks(from: from, to: to, t: progress(at: now))
        }

        func progress(at now: Date) -> Double {
            let elapsed = max(0, now.timeIntervalSince(start))
            guard elapsed < Self.settle else { return 1 }
            let omega = 2 * Double.pi / Self.response
            return 1 - (1 + omega * elapsed) * exp(-omega * elapsed)
        }

        func done(at now: Date) -> Bool { now.timeIntervalSince(start) >= Self.settle }
    }

    struct Mark {
        var item: Item
        var was: Item?
        var swap = false
        var fade = 1.0
        var presence = 1.0
        var leaving = false
        var children: [Mark] = []
    }

    struct Run {
        let moves: Bool
        var marks: [Mark]
    }

    static func marks(_ items: [Item]) -> [Mark] {
        items.map { Mark(item: $0, children: marks($0.items ?? [])) }
    }

    static func runs(_ marks: [Mark]) -> [Run] {
        let blendedOverMotion = marks.lastIndex { $0.item.blend != nil }.flatMap { last in
            marks[...last].contains { $0.item.moves } ? last : nil
        } ?? -1
        var runs: [Run] = []
        for (index, mark) in marks.enumerated() {
            let moves = index <= blendedOverMotion || mark.item.moves
            if runs.last?.moves == moves { runs[runs.count - 1].marks.append(mark) } else { runs.append(Run(moves: moves, marks: [mark])) }
        }
        return runs
    }

    static func marks(from old: [Item], to new: [Item], t: Double) -> [Mark] {
        func key(_ item: Item, _ index: Int) -> String { item.id.map { "id:" + $0 } ?? "\(index):" + item.kind }
        var before: [String: Item] = [:]
        for (index, item) in old.enumerated() { before[key(item, index)] = item }
        var kept = Set<String>()
        var drawn: [Mark] = []
        for (index, item) in new.enumerated() {
            let name = key(item, index)
            if let prior = before[name], prior.kind == item.kind {
                kept.insert(name)
                drawn.append(glide(prior, item, t))
            } else {
                drawn.append(Mark(item: item, presence: t, children: marks(item.items ?? [])))
            }
        }
        let leaving = old.enumerated().filter { !kept.contains(key($0.element, $0.offset)) }.map {
            Mark(item: $0.element, presence: 1 - t, leaving: true, children: marks($0.element.items ?? []))
        }
        return leaving + drawn
    }

    static func snapshot(_ marks: [Mark]) -> [Item] {
        marks.filter { !$0.leaving }.map { mark in
            var item = mark.item
            if item.items != nil { item.items = snapshot(mark.children) }
            if mark.presence < 1 { item.opacity = (item.opacity ?? 1) * mark.presence }
            return item
        }
    }

    private static func glide(_ old: Item, _ new: Item, _ t: Double) -> Mark {
        func mix(_ a: Double?, _ b: Double?) -> Double? {
            guard let a, let b else { return b }
            return a + (b - a) * t
        }
        var item = new
        item.x = mix(old.x, new.x); item.y = mix(old.y, new.y)
        item.w = mix(old.w, new.w); item.h = mix(old.h, new.h); item.r = mix(old.r, new.r)
        item.cx = mix(old.cx, new.cx); item.cy = mix(old.cy, new.cy)
        item.x1 = mix(old.x1, new.x1); item.y1 = mix(old.y1, new.y1)
        item.x2 = mix(old.x2, new.x2); item.y2 = mix(old.y2, new.y2)
        item.from = mix(old.from, new.from); item.to = mix(old.to, new.to)
        item.size = mix(old.size, new.size); item.line = mix(old.line, new.line)
        item.blur = mix(old.blur, new.blur); item.tracking = mix(old.tracking, new.tracking); item.width = mix(old.width, new.width)
        if old.scale != nil || new.scale != nil { item.scale = mix(old.scale ?? 1, new.scale ?? 1) }
        if old.rotate != nil || new.rotate != nil { item.rotate = mix(old.rotate ?? 0, new.rotate ?? 0) }
        item.opacity = mix(old.opacity ?? 1, new.opacity ?? 1)
        if let a = old.points, let b = new.points, a.count == b.count, zip(a, b).allSatisfy({ $0.count == $1.count }) {
            item.points = zip(a, b).map { pair in zip(pair.0, pair.1).map { $0 + ($1 - $0) * t } }
        }
        if let a = old.glow, let b = new.glow { item.glow?.radius = a.radius + (b.radius - a.radius) * t }
        if let a = old.shadow, let b = new.shadow {
            item.shadow?.radius = a.radius + (b.radius - a.radius) * t
            item.shadow?.x = mix(a.x ?? 0, b.x ?? 0)
            item.shadow?.y = mix(a.y ?? 0, b.y ?? 0)
        }
        var mark = Mark(item: item, fade: t, children: marks(from: old.items ?? [], to: new.items ?? [], t: t))
        var ghost = item
        ghost.fill = old.fill; ghost.stroke = old.stroke; ghost.color = old.color
        if old.fill != new.fill || old.stroke != new.stroke || old.color != new.color { mark.was = ghost }
        if new.kind == "text", let a = old.text, let b = new.text, a != b {
            if let rolled = rolled(a, b, t) {
                mark.item.text = rolled
                mark.was?.text = rolled
            } else {
                ghost.text = a
                mark.was = ghost
                mark.swap = true
            }
        }
        return mark
    }

    static func rolled(_ old: String, _ new: String, _ t: Double) -> String? {
        let a = Array(old), b = Array(new)
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        func numeric(_ character: Character) -> Bool { character.isASCII && (character.isNumber || character == "," || character == ".") }
        while head > 0, numeric(a[head - 1]) { head -= 1 }
        while tail > 0, numeric(a[a.count - tail]) { tail -= 1 }
        if head > 0, a[head - 1] == "-", head == 1 || !(a[head - 2].isLetter || a[head - 2].isNumber) { head -= 1 }
        guard let from = Figure(String(a[head..<(a.count - tail)])), let to = Figure(String(b[head..<(b.count - tail)])) else { return nil }
        return String(a[..<head]) + to.words(for: from.value + (to.value - from.value) * t) + String(a[(a.count - tail)...])
    }

    private struct Figure {
        let value: Double
        let decimals: Int
        let grouped: Bool

        init?(_ words: String) {
            let unsigned = words.hasPrefix("-") ? String(words.dropFirst()) : words
            let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let whole = parts.first, whole.first?.isNumber == true,
                  whole.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ",") }),
                  parts.count == 1 || (!parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && $0.isNumber }),
                  let value = Double(unsigned.replacingOccurrences(of: ",", with: "")) else { return nil }
            self.value = words.hasPrefix("-") ? -value : value
            decimals = parts.count == 2 ? parts[1].count : 0
            grouped = whole.contains(",")
        }

        func words(for value: Double) -> String {
            let fixed = String(format: "%.\(decimals)f", abs(value))
            let parts = fixed.split(separator: ".", omittingEmptySubsequences: false)
            var whole = String(parts[0])
            if grouped {
                var digits = Array(whole)
                var index = digits.count - 3
                while index > 0 { digits.insert(",", at: index); index -= 3 }
                whole = String(digits)
            }
            let negative = value < 0 && fixed.contains(where: { $0.isNumber && $0 != "0" })
            return (negative ? "-" : "") + whole + (parts.count == 2 ? "." + parts[1] : "")
        }
    }
}
