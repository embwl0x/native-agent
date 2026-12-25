import NativeAgentShared
// Blueprint: | `DocumentAlignment.swift` | One side of a document against the passages it began from, in order: what each of those passages is now (the same, changed, or nil once taken out) and the passages added before each; between passages that did not change, those that share the most words are the same passage |

struct DocumentAlignment {
    private(set) var kept: [TextPassages.Passage?]
    private(set) var added: [[TextPassages.Passage]]

    init(of side: [TextPassages.Passage], to base: [TextPassages.Passage]) {
        kept = Array(repeating: nil, count: base.count)
        added = Array(repeating: [], count: base.count + 1)
        var went: Set<Int> = [], came: Set<Int> = []
        for change in side.map(\.words).difference(from: base.map(\.words)) {
            switch change {
            case .remove(let offset, _, _): went.insert(offset)
            case .insert(let offset, _, _): came.insert(offset)
            }
        }
        var at = 0, sideAt = 0
        while at < base.count || sideAt < side.count {
            let start = at, sideStart = sideAt
            while at < base.count, went.contains(at) { at += 1 }
            while sideAt < side.count, came.contains(sideAt) { sideAt += 1 }
            pair(Array(side[sideStart..<sideAt]), with: Array(base[start..<at]), from: start)
            guard at < base.count, sideAt < side.count else { continue }
            kept[at] = side[sideAt]
            (at, sideAt) = (at + 1, sideAt + 1)
        }
    }

    private mutating func pair(_ side: [TextPassages.Passage], with base: [TextPassages.Passage], from start: Int) {
        guard !base.isEmpty, !side.isEmpty else {
            added[start + base.count] += side
            return
        }
        let baseWords = base.map(Self.vocabulary), sideWords = side.map(Self.vocabulary)
        var best = Array(repeating: Array(repeating: 0.0, count: side.count + 1), count: base.count + 1)
        func likeness(_ at: Int, _ sideAt: Int) -> Double {
            let shared = baseWords[at].intersection(sideWords[sideAt]).count
            return 0.01 + 2 * Double(shared) / Double(max(1, baseWords[at].count + sideWords[sideAt].count))
        }
        for at in base.indices.reversed() {
            for sideAt in side.indices.reversed() {
                best[at][sideAt] = max(best[at + 1][sideAt + 1] + likeness(at, sideAt), best[at + 1][sideAt], best[at][sideAt + 1])
            }
        }
        var at = 0, sideAt = 0
        while at < base.count, sideAt < side.count {
            if best[at][sideAt] == best[at + 1][sideAt + 1] + likeness(at, sideAt) {
                kept[start + at] = side[sideAt]
                (at, sideAt) = (at + 1, sideAt + 1)
            } else if best[at][sideAt] == best[at + 1][sideAt] { at += 1 }
            else {
                added[start + at].append(side[sideAt])
                sideAt += 1
            }
        }
        added[start + at] += side[sideAt...]
    }

    private static func vocabulary(_ passage: TextPassages.Passage) -> Set<Substring> {
        Set(passage.words.split { $0.isWhitespace || $0.isPunctuation })
    }
}
