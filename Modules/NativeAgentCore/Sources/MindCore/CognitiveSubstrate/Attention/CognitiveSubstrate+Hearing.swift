import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+Hearing.swift` | One comparison of a happening's whole content, passage by passage, with the cares, for the agent's own wondering, and with everything open, to pick the few worth asking about; what the answer touched of the agent's own is settled on its care |

struct LoudestPassage<ID: Hashable & Sendable>: Sendable {
    private(set) var best: [ID: (deviation: Double, passage: String)] = [:]
    private var compared = 0
    var bar: Double { VectorMath.chanceBar(among: compared) }
    var worthAsking: Double { VectorMath.bestOfChance(among: compared) }

    mutating func hear(_ passage: String, _ comparison: VectorMath.CosineQuery, listeners: [(id: ID, vector: [Float])], among background: [[Float]] = []) {
        guard !listeners.isEmpty else { return }
        let standing = VectorMath.standout(background.map { comparison.score($0) } + listeners.map { comparison.score($0.vector) })
        compared += standing.count
        for (index, listener) in listeners.enumerated() {
            guard let deviation = standing[background.count + index], deviation.isFinite,
                  deviation > best[listener.id]?.deviation ?? 0 else { continue }
            best[listener.id] = (deviation, passage)
        }
    }

    var strongest: (id: ID, deviation: Double, passage: String)? {
        best.max { $0.value.deviation < $1.value.deviation }.map { ($0.key, $0.value.deviation, $0.value.passage) }
    }
}

package struct HappeningHearing: Sendable {
    package struct Near: Sendable {
        package let counted: Counted
        package let passage: String
        package let standout: Double
        package let bar: Double

        package init(counted: Counted, passage: String, standout: Double, bar: Double) {
            (self.counted, self.passage, self.standout, self.bar) = (counted, passage, standout, bar)
        }
    }

    package var touch: CareTouchReading = .none
    package var passage: String?
    package var near: [Near]?
    package var movedCares = false

    package init(touch: CareTouchReading = .none, near: [Near]? = nil) {
        self.touch = touch
        self.near = near
    }
}

extension CognitiveSubstrate {
    static let askedAtOnce = 5

    package func ownCounted(hearing content: String, questions: Bool) -> [Counted] {
        let terms = Self.associationTerms(in: content)
        return cares.values.filter { !isSuppressed("care:" + $0.id.uuidString, messageTerms: terms) }.flatMap { care -> [Counted] in
            var open: [Counted] = []
            if care.fadedAt == nil, let stance = care.stance, stance.wouldChangeMind.contains(where: { !$0.isWhitespace }) {
                open.append(Counted(owner: .stance(care: care.id, view: stance), words: stance.text, ends: stance.wouldChangeMind))
            }
            guard questions, care.listens, care.isHeldAlone else { return open }
            return open + care.questions.filter { !content.contains($0.text) }.map {
                Counted(owner: .question(care: care.id, id: $0.id), words: $0.text, ends: $0.text)
            }
        }
    }

    package func hear(_ content: String, from senders: [String], open: [Counted]) async -> HappeningHearing {
        await waitForMaintenanceTransition()
        guard configuration.enabled else { return HappeningHearing() }
        let mind = mindEpoch
        let terms = Self.associationTerms(in: content)
        let unfaded = cares.values.filter { $0.fadedAt == nil }
        let live = unfaded.filter { !isSuppressed("care:" + $0.id.uuidString, messageTerms: terms) }
        guard content.contains(where: { !$0.isWhitespace }), !open.isEmpty || !live.isEmpty else { return HappeningHearing(near: []) }
        var caring = LoudestPassage<UUID>(), counting = LoudestPassage<String>()
        let named = open.filter { senders.contains(where: $0.waits(on:)) }
        do {
            guard try await dependencies.embeddingEpoch() != nil else {
                guard await dependencies.embeddingsOff() else { return HappeningHearing(touch: .unavailable("the embedder is not warm")) }
                return HappeningHearing(touch: .off, near: near(counting, open: open, named: named))
            }
            let passages = await passagesHeard(in: [content])
            var own: [UUID: String] = [:], asked: [String] = []
            for one in open {
                switch one.owner {
                case .question(_, let id): own[id] = one.ends
                case .stance(let care, _): own[care] = one.ends
                case .plan, .step: asked.append(one.ends)
                }
            }
            for start in stride(from: 0, to: passages.count, by: Self.careTouchPassages) {
                let batch = Array(passages[start..<min(start + Self.careTouchPassages, passages.count)])
                guard let found = try await careVectorLookup(queries: batch, standing: asked, among: unfaded, falsifiers: own, turn: nil) else {
                    return await dependencies.embeddingsOff() ? HappeningHearing(touch: .off, near: near(counting, open: open, named: named))
                        : HappeningHearing(touch: .unavailable("the embedder is not warm"))
                }
                let wholes = unfaded.compactMap { found.cares[$0.id] }
                let cares = live.compactMap { care in found.cares[care.id].map { (id: care.id, vector: $0) } }
                let listeners = open.compactMap { one -> (id: String, vector: [Float])? in
                    let vector: [Float]? = switch one.owner {
                    case .question(_, let id): found.falsifiers[id]
                    case .stance(let care, _): found.falsifiers[care]
                    case .plan, .step: found.queries[one.ends]
                    }
                    return vector.map { (id: one.key, vector: $0) }
                }
                guard batch.allSatisfy({ found.queries[$0] != nil }), wholes.count == unfaded.count, listeners.count == open.count else {
                    return HappeningHearing(touch: .unavailable("the comparison did not include everything that listens"))
                }
                for passage in batch {
                    let comparison = VectorMath.CosineQuery(found.queries[passage])
                    caring.hear(passage, comparison, listeners: cares)
                    counting.hear(passage, comparison, listeners: listeners, among: wholes)
                }
            }
        } catch {
            careMeaningUnread(error)
            return HappeningHearing(touch: .unavailable(error.localizedDescription))
        }
        await waitForMaintenanceTransition()
        guard mind == mindEpoch, configuration.enabled else {
            return HappeningHearing(touch: .unavailable("the mind changed while this was being compared"))
        }
        var heard = HappeningHearing(near: near(counting, open: open, named: named))
        if let nearest = caring.strongest, let care = cares[nearest.id] {
            heard.touch = .touches(care: care, standout: nearest.deviation, bar: caring.bar, charge: care.charge(at: dependencies.now()),
                                   crossed: nil, answers: nil)
            heard.passage = nearest.passage
        }
        return heard
    }

    private func near(_ counting: LoudestPassage<String>, open: [Counted], named: [Counted]) -> [HappeningHearing.Near] {
        let bar = counting.worthAsking, called = Set(named.map(\.key))
        let picked = open.compactMap { one -> HappeningHearing.Near? in
            let best = counting.best[one.key]
            guard called.contains(one.key) || best.map({ $0.deviation >= bar }) == true else { return nil }
            return .init(counted: one, passage: best?.passage ?? "", standout: max(best?.deviation ?? 0, bar), bar: bar)
        }.sorted { (called.contains($0.counted.key) ? 1 : 0, $0.standout) > (called.contains($1.counted.key) ? 1 : 0, $1.standout) }
        return Array(picked.prefix(Self.askedAtOnce))
    }

    package func settle(_ touched: [HappeningHearing.Near], in heard: HappeningHearing, source: String) async throws -> HappeningHearing {
        await waitForMaintenanceTransition()
        guard configuration.enabled else { return heard }
        var heard = heard
        var crossed: (reading: CareTouchReading.Crossing, words: String)?, answers: (reading: CareTouchReading.Answer, words: String)?
        var asking: [OpenQuestion] = [], matched: [UUID: (deviation: Double, passage: String)] = [:]
        for near in touched.sorted(by: { $0.standout > $1.standout }) {
            switch near.counted.owner {
            case .plan, .step: continue
            case .stance(let id, let view):
                guard crossed == nil, let care = cares[id], care.fadedAt == nil, care.stance == view else { continue }
                crossed = (.init(care: care, standout: near.standout, bar: near.bar), near.passage)
            case .question(let id, let question):
                guard let care = cares[id] else { continue }
                asking.append(OpenQuestion(care: id, id: question, text: near.counted.words))
                matched[question] = (near.standout, near.passage)
                if answers == nil {
                    answers = (.init(care: care, question: near.counted.words, standout: near.standout, bar: near.bar), near.passage)
                }
            }
        }
        guard crossed != nil || answers != nil else { return heard }
        if case .touches(let care, let standout, let bar, let charge, _, _) = heard.touch {
            heard.touch = .touches(care: care, standout: standout, bar: bar, charge: charge, crossed: crossed?.reading, answers: answers?.reading)
        } else if let care = crossed?.reading.care ?? answers?.reading.care {
            heard.touch = .touches(care: care, standout: nil, bar: touched.first?.bar ?? 0, charge: care.charge(at: dependencies.now()),
                                   crossed: crossed?.reading, answers: answers?.reading)
        }
        heard.passage = crossed?.words ?? answers?.words
        if let bar = touched.first?.bar, !asking.isEmpty {
            heard.movedCares = try await settleTouched(matched, bar: bar, asking: asking, source: source, sparing: [], movedBy: nil, alsoHeardAs: [])
        }
        return heard
    }
}
