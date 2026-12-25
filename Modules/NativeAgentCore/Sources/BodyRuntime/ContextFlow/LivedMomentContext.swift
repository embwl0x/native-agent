import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `LivedMomentContext.swift` | Admit and recheck live stories and steering, reuse the vectors of unchanged moments and bring the request’s ranked exchanges outside replay and ordinary recall to the felt cares |

struct LivedMomentContext: ContextCompiledProjectionProvider, Sendable {
    static let owner = "nativeagent.lived-moments"
    static let namespace = "cares"
    static let embedderNamespace = "embedder"
    static let surfaces = KnowledgeGraphContext.surfaces
    private static let schemaVersion = "lived-moment-context-v2"
    private static let exchangeKind = "lived_exchange"
    private static let reflectionKind = "lived_reflection"
    private static let vectorBatch = 64

    final class Stories: Sendable {
        enum Held: Sendable {
            case pending
            case cleared
            case live([UUID: CognitiveCare])

            var cares: [UUID: CognitiveCare]? {
                if case .live(let cares) = self { return cares }
                return nil
            }
        }

        private let current = Mutex<Held>(.pending)
        private let unsettled = Mutex<Set<UUID>>([])

        var owed: Set<UUID> { unsettled.withLock { $0 } }

        func settle(_ read: Set<UUID>, owing: Set<UUID>) { unsettled.withLock { $0 = $0.subtracting(read).union(owing) } }

        func read() -> Held { current.withLock { $0 } }

        func letGo() { current.withLock { $0 = .pending } }

        func replace(_ cares: [CognitiveCare]?) -> Set<UUID>? {
            let next = cares.map { Held.live(Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })) } ?? .cleared
            return current.withLock { held -> Set<UUID>? in
                let previous = held
                held = next
                let before = previous.cares ?? [:], after = next.cares ?? [:]
                let touched = Set(before.keys).union(after.keys).filter {
                    before[$0]?.about != after[$0]?.about || before[$0]?.story != after[$0]?.story
                }
                if case .pending = previous { return touched }
                return touched.isEmpty && (previous.cares == nil) == (next.cares == nil) ? nil : touched
            }
        }
    }

    struct Moment {
        let id: ContextAtomID
        let at: Date
        let source: String
        let exchange: String?
        let opening: String?
        let words: String
        let detail: String
        let moved: Double
    }

    var projectionIdentifier: String { Self.owner }
    var invalidationNamespaces: Set<String> { [Self.namespace, Self.embedderNamespace] }
    var invalidationSourceURL: URL? { nil }
    var readsAllAfterFailure: Bool { true }
    let stories: Stories
    private let memory: MemoryStore
    private let dataRoot: URL

    init(stories: Stories, memory: MemoryStore, dataRoot: URL) {
        self.stories = stories
        self.memory = memory
        self.dataRoot = dataRoot
    }

    func isInvalidated(by change: DerivedSourceChange) -> Bool {
        change.semantic && (invalidationNamespaces.contains(change.namespace)
            || change.namespace == "memory-v2" && change.stableID == "embedding-epoch")
    }

    func compiledProjection(
        previousSources: ContextCompiledSources, touchedMemoryIDs: Set<String>?
    ) async throws -> ContextCompiledProjectionResult {
        let cares: [UUID: CognitiveCare]
        switch stories.read() {
        case .pending: return ContextCompiledProjectionResult(changedSources: [])
        case .cleared: cares = [:]
        case .live(let live): cares = live
        }
        let told = touchedMemoryIDs.map { Set($0.compactMap(UUID.init(uuidString:))).union(stories.owed) }
        let lived = (told.map { $0.compactMap { cares[$0] } } ?? Array(cares.values)).sorted { $0.id.uuidString < $1.id.uuidString }.map { ($0, Self.moments($0)) }
        let checked = told.map { told in
            Set(told.map(Self.sourceID))
                .union(Set(previousSources.ids(owner: Self.owner)).subtracting(cares.keys.map(Self.sourceID)))
        }
        var clean: Set<String> = []
        var failures: [ContextSourceID: String] = [:]
        do {
            clean = try await ChatHistoryIndex.shared(dataRoot: dataRoot).cleanExchanges(Set(lived.flatMap { $0.1 }.compactMap(\.exchange)))
        } catch is CancellationError { throw CancellationError() }
        catch {
            for (care, moments) in lived where moments.contains(where: { $0.exchange != nil }) {
                failures[Self.sourceID(care.id)] = "Lived moments unavailable: who spoke and steered their exchanges could not be read (\(error.localizedDescription))"
            }
        }
        let admitted = lived.compactMap { care, moments -> (CognitiveCare, [Moment])? in
            guard failures[Self.sourceID(care.id)] == nil else { return nil }
            let kept = moments.filter { $0.exchange.map(clean.contains) ?? true }
            return kept.isEmpty ? nil : (care, kept)
        }
        let epoch = try await memory.embeddingEpoch()?.rawValue
        var vectors: [ContextAtomID: ContextEmbedding] = [:]
        var batch: [Moment] = []
        if let epoch, !admitted.isEmpty {
            var held: [ContextAtomID: (body: String, vector: ContextEmbedding)] = [:]
            for (care, _) in admitted {
                for atom in previousSources[Self.sourceID(care.id)]?.atoms ?? [] {
                    if let vector = atom.embedding, vector.modelFingerprint == epoch {
                        held[atom.id] = (atom.body, vector)
                    }
                }
            }
            for (_, moments) in admitted {
                for moment in moments {
                    if let prior = held[moment.id], prior.body.utf8.elementsEqual(moment.words.utf8) {
                        vectors[moment.id] = prior.vector
                    } else if batch.count < Self.vectorBatch {
                        batch.append(moment)
                    }
                }
            }
        }
        if let epoch, !batch.isEmpty {
            do {
                if let read = try await memory.embedIfWarmWithEpoch(batch.map(\.words)), read.epoch.rawValue == epoch {
                    for (moment, values) in zip(batch, read.vectors) {
                        vectors[moment.id] = ContextEmbedding(modelFingerprint: epoch, values: values)
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                let waiting = Set(batch.map(\.id))
                for (care, moments) in admitted where moments.contains(where: { waiting.contains($0.id) }) {
                    failures[Self.sourceID(care.id)] = "Lived moment vectors could not be made (\(error.localizedDescription))"
                }
            }
        }
        let sources = admitted.filter { failures[Self.sourceID($0.0.id)] == nil }.map { Self.source($0.0, $0.1, vectors: vectors) }
        let settled = Set(sources.filter { source in
            previousSources[source.descriptor.id]?.sourceHash == source.sourceHash && source.atoms.allSatisfy { $0.embedding != nil }
        }.map(\.descriptor.id))
        let keptCounts = Dictionary(admitted.map { ($0.0.id, $0.1.count) }, uniquingKeysWith: { first, _ in first })
        stories.settle(told ?? Set(cares.keys), owing: Set(lived.lazy.filter { care, moments in
            !moments.isEmpty && (keptCounts[care.id] != moments.count || !settled.contains(Self.sourceID(care.id)))
        }.map { $0.0.id }))
        guard let checked else {
            return ContextCompiledProjectionResult(owner: Self.owner, currentSources: sources, previousSources: previousSources,
                                                   sourceFailures: failures, verifiedSources: sources)
        }
        var result = ContextCompiledProjectionResult(
            changedSources: sources.filter { previousSources[$0.descriptor.id]?.sourceHash != $0.sourceHash },
            removedSourceIDs: checked.filter { previousSources[$0] != nil }.subtracting(sources.map(\.descriptor.id)).subtracting(failures.keys),
            sourceFailures: failures, verifiedSources: sources)
        result.checkedSourceIDs = checked
        return result
    }

    func didPublish(generation: ContextStoredGeneration, replacedSourceIDs: Set<ContextSourceID>?, previous: ContextStoredGeneration?) {
        let progressed = generation.containsAtom(owner: Self.owner, in: replacedSourceIDs) { atom in
            guard let vector = atom.embedding else { return false }
            guard let previous, let prior = previous.atoms(id: atom.id).first?.draft,
                  previous.sources(id: prior.sourceID).contains(where: { $0.descriptor.owner == Self.owner }) else { return true }
            return prior.embedding?.modelFingerprint != vector.modelFingerprint || prior.body != atom.body
        }
        guard progressed, generation.containsAtom(owner: Self.owner, where: { $0.embedding == nil }) else { return }
        Task {
            await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
                namespace: Self.namespace, stableID: "lived-moment-vectors", operation: .changed, reason: "lived_moment_vectors"))
        }
    }

    func verify(_ chosen: [ContextStoredAtom], in generation: ContextStoredGeneration,
                surface: ContextSurface) async -> ContextTurnExclusion {
        let mine = chosen.filter { atom in
            generation.sources(id: atom.draft.sourceID).contains { $0.descriptor.owner == Self.owner }
        }
        guard !mine.isEmpty else { return ContextTurnExclusion() }
        guard stories.read().cares != nil else { return ContextTurnExclusion(atomIDs: Set(mine.map(\.draft.id))) }
        let exchanges = Dictionary(mine.compactMap { atom in Self.exchange(of: atom.draft).map { (atom.draft.id, $0) } },
                                   uniquingKeysWith: { first, _ in first })
        let clean: Set<String>
        do { clean = try await ChatHistoryIndex.shared(dataRoot: dataRoot).cleanExchanges(Set(exchanges.values)) }
        catch {
            return ContextTurnExclusion(atomIDs: Set(mine.map(\.draft.id)), unverified: Set(mine.map(\.draft.sourceID)).sorted().map {
                ContextDegradedSourceNotice(sourceID: $0, reason: "who spoke and steered its exchange could not be confirmed (\(error.localizedDescription))")
            })
        }
        let steered = Set(exchanges.filter { !clean.contains($0.value) }.keys)
        if !steered.isEmpty {
            await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
                namespace: Self.namespace, stableID: "lived-exchange-steering", operation: .changed, reason: "lived_exchange_steered"))
        }
        guard let cares = stories.read().cares else { return ContextTurnExclusion(atomIDs: Set(mine.map(\.draft.id))) }
        let wanted = Set(mine.map(\.draft.sourceID))
        var live: [ContextAtomID: String] = [:]
        for care in cares.values where wanted.contains(Self.sourceID(care.id)) {
            for moment in Self.moments(care) { live[moment.id] = moment.words }
        }
        return ContextTurnExclusion(atomIDs: Set(mine.filter { atom in
            !Self.surfaces.contains(surface) || live[atom.draft.id] != atom.draft.body || steered.contains(atom.draft.id)
        }.map(\.draft.id)))
    }

    static func reminders(in context: TurnContext, among cares: [CognitiveCare]) async -> CognitiveReminderRead.Result {
        guard let prepared = context.fluidContextTurn, let epoch = prepared.need.queryEmbeddingModelFingerprint else { return ([], []) }
        let packet = prepared.packet, generation = prepared.generation
        let held = Set(packet.selectedItems.compactMap { item in
            generation.atoms(id: item.pointer.atomID).first.flatMap { origin(of: $0.draft)?.source }
        })
        let ranks = Dictionary(packet.receipt.memoryRecall.compactMap { score -> (ContextAtomID, Double)? in
            guard !score.passed, score.associationSeed == nil, score.reading != nil,
                  let rank = score.rank, rank.isFinite else { return nil }
            return (score.atomID, rank)
        }, uniquingKeysWith: max)
        guard !ranks.isEmpty else { return ([], []) }
        let unavailable = Set(packet.degradedSources.map(\.sourceID))
        var candidates: [(atom: ContextStoredAtom, match: CognitiveReminderRead.Match)] = []
        for care in cares {
            let source = sourceID(care.id)
            guard prepared.need.authorization.allowedSourceIDs.contains(source), !unavailable.contains(source) else { continue }
            for moment in moments(care) where moment.moved != 0 && !held.contains(moment.source) {
                guard let rank = ranks[moment.id], let exchange = moment.exchange,
                      let atom = generation.atoms(id: moment.id).first(where: { $0.validToGeneration == nil }),
                      atom.draft.sourceID == source, atom.draft.body == moment.words,
                      atom.draft.embedding?.modelFingerprint == epoch,
                      let original = origin(of: atom.draft), original.source == moment.source, let message = original.message,
                      let place = HistoryPlace(reference: "history:" + exchange, session: message.session),
                      place.message == message.id, !place.isHeld(in: context.historyIdentities),
                      context.historyReplaySpec?.currentUser.map({ place.answers($0.place) }) != true else { continue }
                let match: CognitiveReminderRead.Match = (
                    care: care.id, source: moment.source, pointer: place.locator, atom: moment.id,
                    at: moment.at, positive: moment.moved > 0, detail: moment.detail, rank: rank)
                candidates.append((atom, match))
            }
        }
        guard !candidates.isEmpty else { return ([], []) }
        let leads = context.historyReplaySpec?.historyLeads?.select(excluding: context.historyIdentities)
        let check = await prepared.verify(candidates.map(\.atom))
        let failed = Set(check.unverified.map(\.sourceID))
        let matches = candidates.filter { atom, match in
            !failed.contains(atom.draft.sourceID) && !check.atomIDs.contains(match.atom)
                && leads?.passages.contains(where: { $0.place.locator == match.pointer }) != true
        }.map(\.match)
        return (matches, check.unverified.map(\.reason))
    }

    static func origin(of draft: ContextAtomDraft) -> (source: String, message: (session: String, id: String)?)? {
        if let exchange = exchange(of: draft), let slash = exchange.firstIndex(of: "/") {
            let session = String(exchange[..<slash]), message = String(exchange[exchange.index(after: slash)...])
            let openable = [session, message].allSatisfy { part in
                part.utf8.count <= 200 && !part.contains("]") && !part.contains(where: \.isWhitespace)
                    && !NativeContextProjectionText.containsDisallowedControl(part)
            }
            return (source: "exchange:" + exchange, message: openable ? (session: session, id: message) : nil)
        }
        return draft.entities.first { $0.kind == reflectionKind }.map { (source: "reflection:" + $0.id, message: nil) }
    }

    private static func exchange(of draft: ContextAtomDraft) -> String? {
        draft.entities.first { $0.kind == exchangeKind }?.id
    }

    static func moments(_ care: CognitiveCare) -> [Moment] {
        let sourceID = sourceID(care.id)
        let about = NativeContextProjectionText.clean(care.about)
        var positions: [[String]: Int] = [:]
        var moments: [Moment] = []
        for moment in care.recalledStory {
            let key = [moment.source, String(moment.at.timeIntervalSince1970.bitPattern), moment.felt]
            let position = positions[key, default: 0]
            positions[key] = position + 1
            let exchange: String?
            if moment.source.hasPrefix("exchange:") {
                let pair = String(moment.source.dropFirst("exchange:".count))
                guard let slash = pair.firstIndex(of: "/"), slash != pair.startIndex, pair.index(after: slash) != pair.endIndex else { continue }
                exchange = pair
            } else if moment.source.hasPrefix("reflection:"), moment.source.count > "reflection:".count {
                exchange = nil
            } else { continue }
            let said = NativeContextProjectionText.clean(moment.understood ?? moment.note)
            let felt = NativeContextProjectionText.clean(moment.felt)
            guard !about.isEmpty, !said.isEmpty else { continue }
            let pointer = moment.project.map { " · " + $0.pointer } ?? ""
            let words = about + ": " + said + (felt.isEmpty ? "" : " (felt \(felt))") + pointer
            guard !NativeContextProjectionText.containsDisallowedControl(words),
                  !ContextSecretContentPolicy.containsSecretLikeContent(words) else { continue }
            let id = ContextStableID.atom(sourceID: sourceID, kind: .memory, headingPath: [], blockAnchor: "lived-"
                + ContextStableID.digest(parts: key + [String(position)]))
            moments.append(Moment(id: id, at: moment.at, source: moment.source, exchange: exchange,
                                  opening: moment.project?.opening, words: words, detail: said,
                                  moved: moment.moved.isFinite ? moment.moved : 0))
        }
        return moments
    }

    private static func source(_ care: CognitiveCare, _ moments: [Moment],
                               vectors: [ContextAtomID: ContextEmbedding]) -> ContextCompiledSource {
        let sourceID = sourceID(care.id)
        let hash = ContextStableID.digest(parts: [schemaVersion] + moments.map {
            [$0.id.rawValue, $0.source, $0.words, String($0.at.timeIntervalSince1970.bitPattern), String($0.moved.bitPattern),
             vectors[$0.id]?.modelFingerprint ?? ""].joined(separator: "\u{1f}")
        })
        let descriptor = ContextSourceDescriptor(id: sourceID, owner: owner, kind: .memory, canonicalLocator: locator(care.id),
            authority: .inferred, privacy: .localPrivate, permittedSurfaces: surfaces, injectionPolicy: .adaptive)
        let atoms = moments.map { moment in
            let body = moment.words
            let origin = moment.exchange.map { ContextEntity(kind: exchangeKind, id: $0, label: "") }
                ?? ContextEntity(kind: reflectionKind, id: String(moment.source.dropFirst("reflection:".count)), label: "")
            return ContextAtomDraft(
                id: moment.id, sourceID: sourceID, kind: .memory, headingPath: [],
                sourceRange: ContextSourceRange(utf8Start: 0, utf8End: body.utf8.count), sourceHash: hash, body: body,
                authority: .inferred, confidence: 1,
                freshness: ContextFreshness(updatedAt: moment.at, createdAt: moment.at, recallSeedAt: moment.at),
                privacy: .localPrivate, permittedSurfaces: surfaces, injectionPolicy: .adaptive, contentRole: .memory,
                entities: [origin], triggers: NativeContextProjectionText.triggers(moment.words),
                activation: abs(moment.moved), embedding: vectors[moment.id])
        }
        return ContextCompiledSource(descriptor: descriptor, sourceHash: hash, atoms: atoms)
    }

    private static func locator(_ care: UUID) -> String { "cares/" + care.uuidString.lowercased() }

    static func sourceID(_ care: UUID) -> ContextSourceID {
        ContextStableID.source(owner: owner, locator: locator(care))
    }
}
