import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `LivedMomentContext.swift` | Admit and recheck live stories and steering, reuse exact usable vectors and withhold only cares with damaged evidence |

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

        func read() -> Held { current.withLock { $0 } }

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

    final class Unembeddable: Sendable {
        private let marks = Mutex<[ContextAtomID: [String]]>([:])

        func holds(_ id: ContextAtomID, words: String, epoch: String?) -> Bool {
            marks.withLock { marks in
                guard let mark = marks[id], mark.count == 2 else { return false }
                return mark[1] == words && (epoch == nil || mark[0] == epoch)
            }
        }

        func mark(_ id: ContextAtomID, words: String, epoch: String) {
            marks.withLock { $0[id] = [epoch, words] }
        }
    }

    struct Moment {
        let id: ContextAtomID
        let at: Date
        let source: String
        let exchange: String?
        let words: String
        let moved: Double
    }

    var projectionIdentifier: String { Self.owner }
    var invalidationNamespaces: Set<String> { [Self.namespace, Self.embedderNamespace] }
    var invalidationSourceURL: URL? { nil }
    let stories: Stories
    private let unembeddable = Unembeddable()
    private let memory: MemoryStore
    private let store: ContextSQLiteStore
    private let dataRoot: URL

    init(stories: Stories, memory: MemoryStore, store: ContextSQLiteStore, dataRoot: URL) {
        self.stories = stories
        self.memory = memory
        self.store = store
        self.dataRoot = dataRoot
    }

    func isInvalidated(by change: DerivedSourceChange) -> Bool {
        change.semantic && (invalidationNamespaces.contains(change.namespace)
            || change.namespace == "memory-v2" && change.stableID == "embedding-epoch")
    }

    private func restoredVectors(_ admitted: [(CognitiveCare, [Moment])], epoch: String) async throws
        -> [ContextAtomID: ContextEmbedding] {
        let active = try await memory.memoryEmbeddingEpochState()
        guard active.activeEpoch == epoch, let width = active.dimensions, width > 0 else { return [:] }
        var wanted: [ContextAtomID: (source: ContextSourceID, body: String)] = [:]
        for (care, moments) in admitted {
            let source = Self.sourceID(care.id)
            for moment in moments { wanted[moment.id] = (source, moment.words) }
        }
        return try await store.retainedEmbeddings(for: wanted, owner: Self.owner, epoch: epoch, dimensions: width)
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
        let lived = cares.values.sorted { $0.id.uuidString < $1.id.uuidString }.map { ($0, Self.moments($0)) }
        var clean: Set<String> = []
        var failures: [ContextSourceID: String] = [:]
        do {
            clean = try await ExperienceStore.at(dataRoot).ownersCleanExchanges(Set(lived.flatMap { $0.1 }.compactMap(\.exchange)))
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
            let previousIDs = Set(previousSources.ids(owner: Self.owner))
            if previousIDs.isEmpty {
                do {
                    vectors = try await restoredVectors(admitted, epoch: epoch)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    for (care, _) in admitted {
                        failures[Self.sourceID(care.id)] = "Lived moment vectors could not be verified (\(error.localizedDescription))"
                    }
                    return ContextCompiledProjectionResult(owner: Self.owner, currentSources: [], previousSources: previousSources,
                                                           sourceFailures: failures, verifiedSources: [])
                }
            }
            var held: [ContextAtomID: (body: String, vector: ContextEmbedding)] = [:]
            for id in previousIDs {
                for atom in previousSources[id]?.atoms ?? [] {
                    if let vector = atom.embedding, vector.modelFingerprint == epoch {
                        held[atom.id] = (atom.body, vector)
                    }
                }
            }
            for (care, moments) in admitted where failures.isEmpty || failures[Self.sourceID(care.id)] == nil {
                for moment in moments {
                    if let prior = held[moment.id], prior.body.utf8.elementsEqual(moment.words.utf8) {
                        vectors[moment.id] = prior.vector
                    } else if batch.count < Self.vectorBatch, vectors[moment.id] == nil,
                              !unembeddable.holds(moment.id, words: moment.words, epoch: epoch) {
                        batch.append(moment)
                    }
                }
            }
        }
        if let epoch, !batch.isEmpty {
            do {
                if let read = try await memory.embedItemsIfWarmWithEpoch(batch.map(\.words)), read.epoch.rawValue == epoch {
                    guard read.items.count == batch.count else {
                        throw NSError(domain: "LivedMoments", code: 1, userInfo: [NSLocalizedDescriptionKey:
                            "the embedder returned \(read.items.count) outcomes for \(batch.count) moments"])
                    }
                    for (moment, item) in zip(batch, read.items) {
                        switch item {
                        case .vector(let values):
                            if !values.isEmpty, values.allSatisfy(\.isFinite) {
                                vectors[moment.id] = ContextEmbedding(modelFingerprint: epoch, values: values)
                            }
                        case .unembeddable:
                            unembeddable.mark(moment.id, words: moment.words, epoch: epoch)
                        }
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
        return ContextCompiledProjectionResult(owner: Self.owner, currentSources: sources, previousSources: previousSources,
                                               sourceFailures: failures, verifiedSources: sources)
    }

    func didPublish(generation: ContextStoredGeneration, replacedSourceIDs: Set<ContextSourceID>?, previous: ContextStoredGeneration?) {
        let progressed = generation.containsAtom(owner: Self.owner, in: replacedSourceIDs) { atom in
            guard let vector = atom.embedding else { return false }
            guard let previous, let prior = previous.atoms(id: atom.id).first?.draft,
                  previous.sources(id: prior.sourceID).contains(where: { $0.descriptor.owner == Self.owner }) else { return true }
            return prior.embedding?.modelFingerprint != vector.modelFingerprint || prior.body != atom.body
        }
        guard progressed, generation.containsAtom(owner: Self.owner, where: {
            $0.embedding == nil && !unembeddable.holds($0.id, words: $0.body, epoch: nil)
        }) else { return }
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
        do { clean = try await ExperienceStore.at(dataRoot).ownersCleanExchanges(Set(exchanges.values)) }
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
        for moment in care.story {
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
            let words = about + ": " + said + (felt.isEmpty ? "" : " (felt \(felt))")
            guard !NativeContextProjectionText.containsDisallowedControl(words),
                  !ContextSecretContentPolicy.containsSecretLikeContent(words) else { continue }
            let id = ContextStableID.atom(sourceID: sourceID, kind: .memory, headingPath: [], blockAnchor: "lived-"
                + ContextStableID.digest(parts: key + [String(position)]))
            moments.append(Moment(id: id, at: moment.at, source: moment.source, exchange: exchange, words: words,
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
