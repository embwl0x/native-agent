import Foundation
import PersistenceCore
import NativeAgentCore

// Blueprint: | `CognitiveSubstrate+CaresSettlement.swift` | Shared stance and complete-link merge transformations; a merge keeps every question still open |

public struct CognitiveCareMerge: Sendable, Equatable {
    public var keep: UUID?
    public var intoIt: [UUID]
    public var why: String

    public init(keep: UUID?, intoIt: [UUID], why: String) {
        self.keep = keep; self.intoIt = intoIt; self.why = why
    }
}

public struct CognitiveCareStanceChange: Sendable, Equatable {
    public var care: UUID
    public var pressure: [Int]
    public var stance: CognitiveCare.Stance

    public init(care: UUID, pressure: [Int], stance: CognitiveCare.Stance) {
        self.care = care; self.pressure = pressure; self.stance = stance
    }
}

extension CognitiveSubstrate {
    func careMergeClusters(among inventory: [CognitiveCare], vectors: [UUID: [Float]], titles: [UUID: [Float]]) -> [[CognitiveCare]] {
        let ordered = inventory.sorted {
            if (titles[$0.id] != nil) != (titles[$1.id] != nil) { return titles[$0.id] != nil }
            return $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id.uuidString < $1.id.uuidString
        }
        let rootsWithoutQuestions = Set(ordered.filter { !holdsQuestions($0) }.map(\.id))
        let near = ordered.map { care -> (standing: [UUID: Double], relatives: [UUID: Double]) in
            let others = ordered.filter { $0.id != care.id }
            func matches(_ vector: [Float]?) -> [UUID: Double] {
                let comparison = VectorMath.CosineQuery(vector)
                let scores = Dictionary(uniqueKeysWithValues: others.map {
                    ($0.id, comparison.score(vectors[$0.id]))
                })
                let nearby = Self.careMeaningStanding(scores, among: others).filter {
                    Set($0.care.with) == Set(care.with)
                        && (care.open == nil || !rootsWithoutQuestions.contains($0.care.id))
                        && ($0.care.open == nil || !rootsWithoutQuestions.contains(care.id))
                }
                return Dictionary(uniqueKeysWithValues: nearby.map { ($0.care.id, $0.deviation) })
            }
            return (matches(vectors[care.id]), titles[care.id].map { matches($0) } ?? [:])
        }
        func link(_ a: Int, _ b: Int) -> (relative: Bool, strength: Double)? {
            let left = ordered[a].id, right = ordered[b].id
            let relative = max(near[a].relatives[right] ?? 0, near[b].relatives[left] ?? 0)
            if relative > 0 { return (true, relative) }
            guard let forward = near[a].standing[right], let backward = near[b].standing[left] else { return nil }
            return (false, min(forward, backward))
        }
        var pairs: [(left: Int, right: Int, relative: Bool, strength: Double)] = []
        for left in ordered.indices {
            for right in ordered.indices where right > left {
                if let pair = link(left, right) { pairs.append((left, right, pair.relative, pair.strength)) }
            }
        }
        pairs.sort {
            if $0.relative != $1.relative { return $0.relative }
            let firstNew = titles[ordered[$0.left].id] != nil
            let secondNew = titles[ordered[$1.left].id] != nil
            if firstNew != secondNew { return firstNew }
            if $0.strength != $1.strength { return $0.strength > $1.strength }
            return $0.left != $1.left ? $0.left < $1.left : $0.right < $1.right
        }
        var used = Set<Int>()
        var clusters: [[CognitiveCare]] = []
        for pair in pairs where !used.contains(pair.left) && !used.contains(pair.right) {
            var cluster = [pair.left, pair.right]
            while cluster.count < 6 {
                let candidates = ordered.indices.compactMap { index -> (index: Int, strength: Double)? in
                    guard !used.contains(index), !cluster.contains(index) else { return nil }
                    let values = cluster.compactMap { link(index, $0)?.strength }
                    guard values.count == cluster.count, let weakest = values.min() else { return nil }
                    return (index, weakest)
                }.sorted { $0.strength != $1.strength ? $0.strength > $1.strength : $0.index < $1.index }
                guard let next = candidates.first else { break }
                cluster.append(next.index)
            }
            clusters.append(cluster.map { ordered[$0] })
            used.formUnion(cluster)
            if clusters.count == 6 { break }
        }
        return clusters
    }

    static func careStancePressure(_ care: CognitiveCare) -> [CognitiveCare.Moment] {
        let lastChange = care.story.lastIndex(where: \.isStanceTransition)
        return care.story.enumerated().compactMap { index, entry in
            guard entry.stancePressure != nil, lastChange.map({ index > $0 }) ?? true else { return nil }
            return entry
        }
    }

    static func settleCareStance(_ stance: CognitiveCare.Stance, source: String,
                                 at now: Date, care: inout CognitiveCare) {
        guard care.stance != stance else { return }
        if let old = care.stance {
            var departure = CognitiveCare.Moment(at: now, moved: 0, by: .agent, felt: "changed my mind",
                                                 note: "used to think: \(old.text)", source: source)
            departure.relinquishedStance = true
            care.record(departure)
        }
        care.stance = stance
        var arrival = CognitiveCare.Moment(at: now, moved: 0, by: .agent, felt: "became", note: stance.text, source: source, stanceChange: stance)
        arrival.relinquishedStance = false
        care.record(arrival)
    }

    static func applyCareStances(_ night: CognitiveCareNight, original: [UUID: CognitiveCare], at now: Date,
                                cares: inout [UUID: CognitiveCare], changed: inout [UUID], outcomes: inout [JSONValue]) -> Int {
        let shown = Dictionary(night.keys.values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var count = 0
        var decided = Set<UUID>()
        for answer in night.stanceChanges {
            func outcome(_ result: String) {
                outcomes.append(.object(["care": .string(answer.care.uuidString),
                    "pressure": .array(answer.pressure.map { .int(Int64($0)) }),
                    "stance": .object(["text": .string(answer.stance.text), "because": .string(answer.stance.because),
                                       "unless": .string(answer.stance.wouldChangeMind)]), "outcome": .string(result)]))
            }
            guard !decided.contains(answer.care), let captured = shown[answer.care],
                  original[answer.care]?.unconsidered == captured.unconsidered, var care = cares[answer.care],
                  care.fadedAt == nil, let old = care.stance, old != answer.stance else {
                outcome("skipped: repeated, changed, missing, faded or unchanged stance"); continue
            }
            let evidence = Self.careStancePressure(captured)
            let indices = Set(answer.pressure)
            guard !indices.isEmpty, indices.allSatisfy({ $0 > 0 && $0 <= evidence.count }),
                  indices.allSatisfy({ evidence[$0 - 1].at <= now }) else {
                outcome("skipped: invalid or future pressure evidence"); continue
            }
            outcome("changed stance")
            Self.settleCareStance(answer.stance, source: night.source, at: now, care: &care)
            cares[care.id] = care
            changed.append(care.id)
            decided.insert(care.id)
            count += 1
        }
        return count
    }

    static func applyCareMerges(_ night: CognitiveCareNight, original: [UUID: CognitiveCare], at now: Date,
                               cares: inout [UUID: CognitiveCare], changed: inout [UUID], outcomes: inout [JSONValue]) -> Int {
        let shown = Dictionary(night.keys.values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var consumed = Set<UUID>()
        var count = 0
        for answer in night.merges {
            let ids = Set(answer.intoIt + [answer.keep].compactMap { $0 })
            func outcome(_ result: String, kept: UUID? = nil) {
                let named = ids.compactMap { (shown[$0] ?? cares[$0]).map { String($0.about.prefix(60)) } }.sorted()
                outcomes.append(.object(["cares": .array(named.map { .string($0) }),
                                         "ids": .array(ids.map(\.uuidString).sorted().map(JSONValue.string)),
                                         "into_it": .array(answer.intoIt.map { .string($0.uuidString) }),
                                         "keep": answer.keep.map { .string($0.uuidString) } ?? .null,
                                         "resolvedKeep": kept.map { .string($0.uuidString) } ?? .null,
                                         "outcome": .string(result),
                                         "why": .string(answer.why)]))
            }
            guard (2...6).contains(ids.count) else { outcome("skipped: \(ids.count) cares, a merge takes 2 to 6"); continue }
            guard consumed.isDisjoint(with: ids) else { outcome("skipped: overlaps an earlier merge tonight"); continue }
            guard night.clusters.contains(where: { ids.isSubset(of: Set($0)) }) else { outcome("skipped: not all in one shown cluster"); continue }
            guard ids.allSatisfy({ id in shown[id] != nil && original[id]?.unconsidered == shown[id]?.unconsidered && cares[id]?.fadedAt == nil }) else {
                outcome("skipped: a care changed, faded or was not shown"); continue
            }
            let members = ids.compactMap { cares[$0] }.sorted {
                $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id.uuidString < $1.id.uuidString
            }
            guard let keep = answer.keep ?? members.first?.id, var kept = cares[keep],
                  members.allSatisfy({ Set($0.with) == Set(kept.with) }) else { outcome(
                      "skipped: the kept care is missing or held with different people"); continue }
            outcome("merged into \(String(kept.about.prefix(60)))", kept: keep)
            let beforeMerge = kept
            kept.record(.init(at: now, moved: 0, by: .agent, felt: "came together", note: answer.why, source: night.source))
            for var other in members where other.id != keep {
                kept.absorbHistory(of: other)
                other.record(.init(at: now, moved: 0, by: .agent, felt: "came together",
                                   note: "became part of \(kept.about)", source: night.source))
                other.fadedAt = now
                other.mergedInto = keep
                cares[other.id] = other
                changed.append(other.id)
                count += 1
            }
            kept.finishPressureTransition(from: beforeMerge, at: now, source: night.source)
            cares[keep] = kept
            changed.append(keep)
            consumed.formUnion(ids)
        }
        return count
    }
}
