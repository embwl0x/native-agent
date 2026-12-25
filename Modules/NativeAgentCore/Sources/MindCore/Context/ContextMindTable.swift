import Darwin
import Foundation
import HashTreeCollections
import NativeAgentCore
// Blueprint: | `ContextMindTable.swift` | `ContextMindTable`: one row number to a memory; its facts worked out once, each word, name and act pointing at its rows; a word says less the more rows, and the words those were drawn from, hold it; made with a generation and patched where a memory changed |

struct ContextMindTable: Sendable {
    final class Row: Sendable {
        let atom: ContextStoredAtom
        let occasion: ContextCorrectionScope.Occasion
        let isMemory: Bool
        let bodyCount: Int
        let bodyWords: Set<String>
        let words: Set<String>
        let heardWords: Set<String>
        let linked: Set<String>
        private let names: Set<String>
        let topicalWords: Set<String>
        let identifiers: Set<String>
        let labelWords: Set<String>
        let acts: Set<String>
        private let text: String
        private let isPlain: Bool

        init(_ atom: ContextStoredAtom) {
            let draft = atom.draft
            self.atom = atom
            occasion = ContextCorrectionScope.Occasion(draft)
            isMemory = ContextSelector.memoryKinds.contains(draft.kind)
            bodyCount = draft.body.count
            let metadata = [draft.deterministicSummary].compactMap { $0 } + draft.headingPath + draft.triggers
                + draft.entities.flatMap { [$0.id, $0.label] }
            bodyWords = ContextSelector.tokens(draft.body)
            let person = MemoryPersonNames(draft.personSpellings)
            linked = person.terms
            names = person.names
            words = bodyWords.union(ContextSelector.tokens(metadata.joined(separator: " "))).union(person.terms)
            heardWords = ContextSelector.tokens(draft.heard ?? "").subtracting(words)
            topicalWords = isMemory ? bodyWords.union(person.terms).union(draft.entities.lazy.filter { $0.kind == ContextCorrectionScope.entityKind }
                .flatMap { ContextSelector.tokens($0.label) }) : []
            identifiers = Set(draft.entities.flatMap {
                ["\($0.kind.lowercased()):\($0.id.lowercased())", "id:\($0.id.lowercased())"]
            })
            labelWords = Set(draft.entities.flatMap { ContextSelector.tokens($0.label) })
            acts = ContextPreparedTurn.acts(of: draft)
            text = ([draft.body] + metadata).joined(separator: " ").lowercased()
            isPlain = ContextMindTable.isPlain(text)
        }

        func says(_ phrase: String, isPlain plainPhrase: Bool) -> Bool {
            if names.contains(phrase) { return true }
            guard isPlain, plainPhrase else { return text.contains(phrase) }
            return text.utf8.withContiguousStorageIfAvailable { text in
                phrase.utf8.withContiguousStorageIfAvailable { phrase in
                    unsafe memmem(text.baseAddress, text.count, phrase.baseAddress, phrase.count) != nil
                }
            }.flatMap { $0 } ?? text.contains(phrase)
        }
    }

    struct Said: Sendable {
        let words: [String: Double]
        let weight: Double

        fileprivate init(_ words: [String: Double]) {
            self.words = words
            weight = words.values.reduce(0, +)
        }

        func sameness(as other: Said) -> Double {
            let shared = words.reduce(0) { other.words[$1.key] == nil ? $0 : $0 + $1.value }
            let whole = weight + other.weight - shared
            return whole > 0 ? shared / whole : 0
        }
    }

    struct Postings: Sendable {
        private var rows: TreeDictionary<String, [Int]> = [:]

        subscript(key: String) -> [Int] { rows[key] ?? [] }

        mutating func add(_ row: Int, under keys: Set<String>) {
            for key in keys { rows[key, default: []].append(row) }
        }

        mutating func remove(_ row: Int, from keys: Set<String>) {
            for key in keys {
                guard var held = rows[key] else { continue }
                rows[key] = nil
                held.removeAll { $0 == row }
                if !held.isEmpty { rows[key] = held }
            }
        }
    }

    private var rows: [Row?] = []
    private var free: [Int] = []
    private var places: TreeDictionary<ContextAtomID, Int> = [:]
    private(set) var order: [Int] = []
    private(set) var words = Postings()
    private var heardWords = Postings()
    private(set) var topicalWords = Postings()
    private(set) var identifiers = Postings()
    private(set) var labelWords = Postings()
    private(set) var acts = Postings()
    private(set) var vectors: ContextVectorIndex

    var count: Int { order.count }
    var slots: Int { rows.count }

    init(_ atoms: [ContextStoredAtom]) {
        let sorted = atoms.sorted { $0.draft.id < $1.draft.id }
        vectors = ContextVectorIndex(sorted.enumerated().map { (row: $0.offset, embedding: $0.element.draft.embedding) })
        rows.reserveCapacity(sorted.count)
        for (row, atom) in sorted.enumerated() {
            rows.append(nil)
            hold(Row(atom), at: row)
            order.append(row)
        }
    }

    subscript(row: Int) -> Row { rows[row]! }

    func rarity(_ word: String) -> Double {
        MemoryRecallScoring.rarity(hits: words[word].count + heardWords[word].count, among: count) / MemoryRecallScoring.rarity(hits: 0, among: count)
    }

    func said(_ words: Set<String>) -> Said { Said(Dictionary(uniqueKeysWithValues: words.map { ($0, rarity($0)) })) }

    func row(of id: ContextAtomID) -> Int? { places[id] }

    func precedes(_ left: Int, _ right: Int) -> Bool { self[left].atom.draft.id < self[right].atom.draft.id }

    func patching(removed: Set<ContextAtomID>, changed: [ContextStoredAtom]) -> Self {
        var next = self
        for id in removed.subtracting(changed.map(\.draft.id)) { next.remove(id) }
        for atom in changed { next.set(atom) }
        return next
    }

    static func isPlain(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 < 0x80 && $0 != 0x0D }
    }

    private mutating func set(_ atom: ContextStoredAtom) {
        let id = atom.draft.id, row: Int
        if let held = places[id] {
            row = held
            release(row)
        } else {
            if let reused = free.popLast() { row = reused } else {
                row = rows.count
                rows.append(nil)
            }
            order.insert(row, at: place(of: id))
        }
        hold(Row(atom), at: row)
        vectors.set(atom.draft.embedding, for: row)
    }

    private mutating func remove(_ id: ContextAtomID) {
        guard let row = places[id] else { return }
        order.remove(at: place(of: id))
        release(row)
        places[id] = nil
        rows[row] = nil
        free.append(row)
        vectors.remove(row)
    }

    private func place(of id: ContextAtomID) -> Int {
        var low = 0, high = order.count
        while low < high {
            let middle = (low + high) / 2
            if self[order[middle]].atom.draft.id < id { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private mutating func hold(_ facts: Row, at row: Int) {
        rows[row] = facts
        places[facts.atom.draft.id] = row
        words.add(row, under: facts.words)
        heardWords.add(row, under: facts.heardWords)
        topicalWords.add(row, under: facts.topicalWords)
        identifiers.add(row, under: facts.identifiers)
        labelWords.add(row, under: facts.labelWords)
        acts.add(row, under: facts.acts)
    }

    private mutating func release(_ row: Int) {
        let facts = self[row]
        words.remove(row, from: facts.words)
        heardWords.remove(row, from: facts.heardWords)
        topicalWords.remove(row, from: facts.topicalWords)
        identifiers.remove(row, from: facts.identifiers)
        labelWords.remove(row, from: facts.labelWords)
        acts.remove(row, from: facts.acts)
    }
}
