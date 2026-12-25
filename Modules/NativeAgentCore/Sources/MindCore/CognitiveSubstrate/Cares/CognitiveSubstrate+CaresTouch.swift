import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `CognitiveSubstrate+CaresTouch.swift` | `CognitiveSubstrate`: the agent's own open questions, quiet ones too, touched passage by passage by what it hears and reads, and one settling of what touched them |

extension CognitiveSubstrate {
    public static let careTouchFelt = "touched"
    static let careTouchMove = 0.1
    static let careTouchPassages = 64

    struct OpenQuestion {
        let care: UUID
        let id: UUID
        let text: String
    }

    package func touchOpenQuestions(heard event: CognitiveEvent, source: String, epoch: UInt64, vector: HeardVector?) async throws {
        guard Self.isUserAuthored(event.kind), event.sourceClass == .userStated, event.turnKind.contributesToLivedState else { return }
        let words = event.summary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard try await touchOpenQuestions(by: [words], source: source, epoch: epoch, sparing: [],
                                           movedBy: careProvenance(for: event, appAuthored: false).source, heard: vector) else {
            throw CognitiveCareNotSaved(detail: "The embedder has an epoch but did not embed, so the user's words cannot be compared with the agent's open questions yet.")
        }
    }

    package func touchOpenQuestions(read texts: [String], source: String, epoch: UInt64, sparing: [UUID], movedBy exchange: String?,
                                    alsoHeardAs happenings: [String], trusted: @escaping @Sendable () -> Bool) async throws -> Bool {
        let own = cares.values.filter { $0.fadedAt == nil || $0.listens }.flatMap(Self.careMemoryTexts).filter { !$0.isEmpty }
        let read = texts.map { text in
            own.reduce(text) { $0.replacingOccurrences(of: $1, with: " ") }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        guard try await touchOpenQuestions(by: read, source: source, epoch: epoch, sparing: sparing, movedBy: exchange,
                                           alsoHeardAs: happenings, trusted: trusted) else {
            try requireMindEpoch(epoch)
            guard configuration.enabled else { return false }
            if await dependencies.embeddingsOff() { return false }
            throw CognitiveCareNotSaved(detail: "The memory embedder did not answer, so what was read cannot be compared with the agent's open questions.")
        }
        return true
    }

    func passagesHeard(in texts: [String]) async -> [String] {
        var sources: [[String]] = []
        for text in texts where !text.isEmpty { sources.append(await dependencies.passages(text)) }
        var heard: [String] = [], seen = Set<String>()
        for depth in 0..<(sources.map(\.count).max() ?? 0) {
            for passages in sources where depth < passages.count {
                if seen.insert(passages[depth]).inserted { heard.append(passages[depth]) }
            }
        }
        return heard
    }

    func openQuestions() -> [OpenQuestion] {
        cares.values.filter { $0.fadedAt == nil || $0.listens }.flatMap { care in
            care.questions.map { OpenQuestion(care: care.id, id: $0.id, text: $0.text) }
        }
    }

    private static func listening(_ care: CognitiveCare, source: String, sparing spared: Set<UUID>, movedBy exchange: String?) -> Bool {
        care.listens && care.isHeldAlone && !spared.contains(care.id)
            && !care.story.contains { ($0.source == source && !$0.isTouch) || $0.source == exchange }
    }

    private func touchOpenQuestions(by texts: [String], source: String, epoch: UInt64, sparing: [UUID], movedBy exchange: String?,
                                    alsoHeardAs happenings: [String] = [], heard: HeardVector? = nil,
                                    trusted: (@Sendable () -> Bool)? = nil) async throws -> Bool {
        await waitForMaintenanceTransition()
        guard configuration.enabled, epoch == mindEpoch else { return trusted == nil }
        guard texts.contains(where: { !$0.isEmpty }) else { return true }
        let spared = Set(sparing.compactMap { CognitiveCare.survivorID(for: $0, among: cares) })
        guard cares.values.contains(where: { Self.listening($0, source: source, sparing: spared, movedBy: exchange) }) else { return true }
        let generation = caringAppraisalGeneration
        let live = cares.values.filter { $0.fadedAt == nil }
        let asking = openQuestions()
        let falsifiers = Dictionary(asking.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        var answering = LoudestPassage<UUID>(), passages: [String] = []
        do {
            guard try await dependencies.embeddingEpoch() != nil else { return trusted == nil }
            passages = await passagesHeard(in: texts)
        } catch { careMeaningUnread(error); throw error }
        for start in stride(from: 0, to: passages.count, by: Self.careTouchPassages) {
            let batch = Array(passages[start..<min(start + Self.careTouchPassages, passages.count)])
            let found: (epoch: String, queries: [String: [Float]], cares: [UUID: [Float]], falsifiers: [UUID: [Float]])?
            do { found = try await careVectorLookup(queries: batch, among: live, falsifiers: falsifiers, turn: nil, heard: heard) }
            catch { careMeaningUnread(error); throw error }
            guard let found, batch.allSatisfy({ found.queries[$0] != nil }), asking.allSatisfy({ found.falsifiers[$0.id] != nil }) else {
                if trusted != nil { return false }
                return await dependencies.embeddingsOff()
            }
            await waitForMaintenanceTransition()
            guard configuration.enabled, epoch == mindEpoch, generation == caringAppraisalGeneration else { return trusted == nil }
            let wholes = live.compactMap { found.cares[$0.id] }
            let open = asking.compactMap { question in found.falsifiers[question.id].map { (id: question.id, vector: $0) } }
            for passage in batch { answering.hear(passage, VectorMath.CosineQuery(found.queries[passage]), listeners: open, among: wholes) }
        }
        if let trusted {
            try requireMindEpoch(epoch)
            guard trusted() else { throw CognitiveCareNotSaved(detail: "Trust changed before the comparison could settle.") }
            guard !passages.isEmpty else { return false }
        }
        _ = try await settleTouched(answering.best, bar: answering.bar, asking: asking, source: source, sparing: spared, movedBy: exchange, alsoHeardAs: happenings)
        return true
    }

    func settleTouched(_ matched: [UUID: (deviation: Double, passage: String)], bar: Double, asking: [OpenQuestion], source: String,
                       sparing spared: Set<UUID>, movedBy exchange: String?, alsoHeardAs happenings: [String]) async throws -> Bool {
        let now = dependencies.now()
        let moved = try await settleCares(at: now) { cares, _ in
            var touched: [UUID] = []
            for question in asking {
                guard let match = matched[question.id], match.deviation >= bar, var care = cares[question.care],
                      Self.listening(care, source: source, sparing: spared, movedBy: exchange), care.questions.contains(where: { $0.id == question.id }),
                      !care.story.contains(where: {
                          ($0.source == source && ($0.question == nil || $0.question == question.id))
                              || (happenings.contains($0.source) && $0.question == question.id)
                      }) else { continue }
                var moment = CognitiveCare.Moment(at: now, moved: Self.careTouchMove * min(2, match.deviation / bar), by: .world,
                    felt: Self.careTouchFelt, note: Self.careTouchQuote(from: match.passage, about: question.text), source: source)
                moment.question = question.id
                care.record(moment) { $0.fadedAt = nil }
                cares[care.id] = care
                touched.append(care.id)
            }
            return touched
        }
        guard !moved.isEmpty else { return false }
        TurnTraceBus.fireFromContext(kind: "care.touched", payload: .object([
            "cares": .array(moved.map { .string($0.uuidString) }), "source": .string(source),
        ]), turn: nil)
        return true
    }

    package static func careTouchQuote(from passage: String, about question: String) -> String {
        guard passage.count > CognitiveCare.noteCharacters else { return passage }
        let sought: Set<Substring> = Set(normalizedCareText(question).split(separator: " ").filter { $0.count > 3 })
        var sentences: [Range<String.Index>] = []
        passage.enumerateSubstrings(in: passage.startIndex..<passage.endIndex, options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
            sentences.append(range)
        }
        var closest = passage.startIndex, shared = 0
        for sentence in sentences {
            let words: Set<Substring> = Set(normalizedCareText(String(passage[sentence])).split(separator: " "))
            let count = sought.intersection(words).count
            if count > shared { closest = sentence.lowerBound; shared = count }
        }
        return String(passage[closest...].prefix(CognitiveCare.noteCharacters))
    }
}
