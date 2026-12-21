import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `CognitiveSubstrate+CaresTouch.swift` | `CognitiveSubstrate`: the agent's own open questions touched by what it lives |

extension CognitiveSubstrate {
    public static let careTouchFelt = "touched"
    static let careTouchMove = 0.1
    static let careTouchReadCharacters = 2_000

    package func touchOpenQuestions(heard event: CognitiveEvent, source: String, epoch: UInt64, vector: HeardVector?) async throws {
        guard Self.isUserAuthored(event.kind), event.sourceClass == .userStated, event.turnKind.contributesToLivedState else { return }
        let words = event.summary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard try await touchOpenQuestions(by: words, source: source, epoch: epoch, sparing: [],
                                           movedBy: careProvenance(for: event, appAuthored: false).source, heard: vector) else {
            throw CognitiveCareNotSaved(detail: "The embedder has an epoch but did not embed, so the user's words cannot be compared with the agent's open questions yet.")
        }
    }

    package func touchOpenQuestions(read text: String, source: String, epoch: UInt64, sparing: [UUID], movedBy exchange: String?) async throws {
        let heard = cares.values.filter { $0.fadedAt == nil }.flatMap(Self.careMemoryTexts).filter { !$0.isEmpty }
            .reduce(text) { $0.replacingOccurrences(of: $1, with: " ") }
        let words = String(heard.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(Self.careTouchReadCharacters))
        _ = try await touchOpenQuestions(by: words, source: source, epoch: epoch, sparing: sparing, movedBy: exchange)
    }

    private func touchOpenQuestions(by words: String, source: String, epoch: UInt64, sparing: [UUID], movedBy exchange: String?,
                                    heard: HeardVector? = nil) async throws -> Bool {
        await waitForMaintenanceTransition()
        guard configuration.enabled, epoch == mindEpoch, !words.isEmpty else { return true }
        let spared = Set(sparing.compactMap { CognitiveCare.survivorID(for: $0, among: cares) })
        func listening(_ care: CognitiveCare) -> Bool {
            care.open != nil && care.fadedAt == nil && care.with.isEmpty && !spared.contains(care.id)
                && !care.story.contains { $0.source == source || $0.source == exchange }
        }
        guard cares.values.contains(where: listening) else { return true }
        let generation = caringAppraisalGeneration
        let live = cares.values.filter { $0.fadedAt == nil }
        var questions: [UUID: String] = [:]
        var asking: [(id: UUID, key: UUID)] = []
        for care in live {
            guard let open = care.open else { continue }
            let key = Self.openQuestionKey(care.id)
            questions[key] = open
            asking.append((care.id, key))
        }
        let found: (epoch: String, queries: [String: [Float]], cares: [UUID: [Float]], falsifiers: [UUID: [Float]])?
        do {
            guard try await dependencies.embeddingEpoch() != nil else { return true }
            found = try await careVectorLookup(queries: [words], among: live, falsifiers: questions, turn: nil, heard: heard)
        } catch { oweCareEmbedding(error); throw error }
        guard let found, let vector = found.queries[words] else { return false }
        await waitForMaintenanceTransition()
        guard configuration.enabled, epoch == mindEpoch, generation == caringAppraisalGeneration else { return true }
        let comparison = VectorMath.CosineQuery(vector)
        let wholes = live.compactMap { care in found.cares[care.id].map { comparison.score($0) } }
        let asked = asking.compactMap { question in
            found.falsifiers[question.key].map { (id: question.id, cosine: comparison.score($0)) }
        }
        let standing = VectorMath.standout(wholes + asked.map(\.cosine))
        let bar = VectorMath.chanceBar(among: standing.count)
        let now = dependencies.now()
        var moved: [UUID: CognitiveCare] = [:]
        for (index, entry) in asked.enumerated() {
            guard let deviation = standing[wholes.count + index], deviation >= bar, var care = cares[entry.id], listening(care) else { continue }
            care.record(CognitiveCare.Moment(at: now, moved: Self.careTouchMove * min(2, deviation / bar), by: .world,
                                             felt: Self.careTouchFelt, note: words, source: source))
            moved[care.id] = care
        }
        guard !moved.isEmpty else { return true }
        let before = cares.filter { moved[$0.key] != nil }
        try await saveCares(Array(moved.keys), at: now, as: moved)
        var behind: [UUID] = []
        for (id, care) in moved {
            if cares[id] == before[id] { cares[id] = care; continue }
            guard var current = cares[id], let moment = care.story.last, listening(current) else { continue }
            current.record(moment)
            cares[id] = current
            behind.append(id)
        }
        markDirty(at: now)
        TurnTraceBus.fireFromContext(kind: "care.touched", payload: .object([
            "cares": .array(moved.keys.map { .string($0.uuidString) }), "source": .string(source),
        ]), turn: nil)
        if !behind.isEmpty { try await saveCares(behind, at: now) }
        return true
    }

    private static func openQuestionKey(_ care: UUID) -> UUID {
        StableHash.sha256UUID(utf8: "care.open|" + care.uuidString)
    }
}
