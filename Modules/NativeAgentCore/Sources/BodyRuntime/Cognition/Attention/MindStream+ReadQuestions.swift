import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MindStream+ReadQuestions.swift` | A thought compares the same checked passages at settlement and after reopening. Its terminal comparison releases the references and any redacted slices held only here. |

extension MindStream {
    private static func dispatches(_ ids: Set<String>, turn: Turn) async throws -> [String: JSONValue] {
        guard !ids.isEmpty else { return [:] }
        var query = ExperienceStore.DetailQuery(kinds: ["tool.dispatch"])
        query.closingDispatchIDs = ids
        let events = try await TurnTracePersistLane(dataRootOverride: turn.dataRoot).events(query).events
        var bodies = [String: JSONValue]()
        for event in events {
            guard let fields = event.payload.objectValue, let id = fields["receipt"]?.objectValue?["id"]?.stringValue,
                  ids.contains(id) else { continue }
            if let handle = fields["result_recovery"]?.objectValue?["result_handle"]?.stringValue {
                bodies[id] = await ProviderToolResultRecoveryStore.shared.whole(handle, dataRoot: turn.dataRoot, turn: turn)
            } else if let text = fields["result"]?.stringValue {
                bodies[id] = try? JSONValue.parse(Data(text.utf8))
            }
        }
        return bodies
    }

    static func keepReadings(_ readings: [ResultReading], turn: Turn) async throws {
        guard let id = boundThoughtID(turn), turn.doorPreview == nil else { return }
        var eligible = [(ResultReading, ResultReading.Sources)]()
        var ids = Set<String>()
        for reading in readings {
            let call = reading.call
            let sources = ResultReading.sources(call.result, name: call.name, input: call.input, turn: turn)
            guard !sources.words.isEmpty || !sources.pages.isEmpty else { continue }
            eligible.append((reading, sources))
            if !sources.words.isEmpty, reading.shown.objectValue?["provider_projection"] == nil, let receipt = reading.dispatchID {
                ids.insert(receipt)
            }
        }
        guard !eligible.isEmpty else { return }
        let bodies = try await dispatches(ids, turn: turn)
        var details = [ExperienceStore.Detail]()
        for (reading, sources) in eligible {
            let read = await reading.read(sources, turn: turn, dispatches: bodies)
            guard !read.passages.isEmpty || read.missing else { continue }
            let row = try JSONEncoder().encode(read)
            details.append(.init(source: Attention.detailSource, at: Date(), subject: id,
                                 kind: ExperienceStore.readingKind, row: row))
        }
        try await ExperienceStore.at(turn.dataRoot).note(details, durable: true)
    }

    private static func readings(_ id: String, at root: URL) async throws -> [ExperienceStore.Detail] {
        try await ExperienceStore.at(root).details(.init(sources: [Attention.detailSource], subjects: [id], kinds: [ExperienceStore.readingKind]))
    }

    static func readClaims(by turn: Turn, thought: String) async throws -> [Experience.Claim] {
        let rows = try await readings(thought, at: turn.dataRoot)
        guard !rows.isEmpty else { return [] }
        let cares = turn.careWakes.map { Experience.Ref(source: "care", id: $0.careID.uuidString) }
        let exchange = turn.afterTurnOrigin.map { Experience.Ref(source: "exchange", id: "exchange:\(Attention.stream)/\($0.messageId)") }
        let refs = rows.map { Experience.Ref(source: ExperienceStore.readingKind, id: SHA256Hex.of($0.row)) }
        return [.init(claim: ExperienceStore.readClaim, evidence: cares + [exchange].compactMap { $0 } + refs)]
    }

    private static func passages(_ thought: Experience, claim: Experience.Claim, epoch: UInt64, root: URL) async throws -> (words: [String], complete: Bool) {
        let expected = claim.evidence.filter { $0.source == ExperienceStore.readingKind }.map(\.id)
        let rows = try await readings(thought.id, at: root)
        let digests = rows.map { SHA256Hex.of($0.row) }
        var complete = !expected.isEmpty && digests == expected
        let wanted = Set(expected)
        var reads = [ResultReading.Read]()
        for (row, digest) in zip(rows, digests) {
            guard wanted.contains(digest), let read = try? JSONDecoder().decode(ResultReading.Read.self, from: row.row),
                  !read.call.isEmpty, read.epoch == String(epoch) else { complete = false; continue }
            reads.append(read)
            if read.missing || read.passages.isEmpty { complete = false }
        }
        let turn = Turn(dataRoot: root, session: Attention.stream)
        let ids = reads.flatMap { $0.passages }.compactMap { passage -> String? in
            if case .dispatch(let id) = passage.source { return id }
            return nil
        }
        let bodies = try await dispatches(Set(ids), turn: turn)
        var retained = [String: JSONValue]()
        var words = [String]()
        for read in reads {
            var group = [String](), step = ResultReading.Path()
            for passage in read.passages {
                let body: JSONValue?
                switch passage.source {
                case .text: body = nil
                case .dispatch(let id): body = bodies[id]
                case .retained(let handle):
                    if retained[handle] == nil {
                        retained[handle] = await ProviderToolResultRecoveryStore.shared.whole(handle, dataRoot: root, turn: turn)
                    }
                    body = retained[handle]
                }
                guard let text = passage.words(in: body) else { complete = false; continue }
                let next = passage.step
                if next != step, !group.isEmpty { words.append(group.joined(separator: "\n")); group = [] }
                step = next
                group.append(text)
            }
            if !group.isEmpty { words.append(group.joined(separator: "\n")) }
        }
        return (words, complete && !words.isEmpty)
    }

    static func compare(_ thought: Experience, run: ThoughtRun, cognition: NativeCognitionRuntime) async {
        guard let claim = thought.claims.first(where: { $0.claim == ExperienceStore.readClaim }) else { return }
        let root = cognition.dataRoot, store = ExperienceStore.at(root)
        let trusted: @Sendable () -> Bool = {
            (run.steering + (thought.steeredBy ?? [])).allSatisfy { PeerDataTaint.ownerTrusts(root, $0) }
        }
        do {
            guard let epoch = run.mindEpoch, await cognition.substrate.forgettingEpochs().mind == epoch else {
                return try await store.settleReading(thought.id, compared: false)
            }
            guard trusted() else { return }
            let read = try await passages(thought, claim: claim, epoch: epoch, root: root)
            var compared = false
            if !read.words.isEmpty {
                try await cognition.warmEmbedderForOwnWork()
                guard trusted() else { return }
                do {
                    compared = try await cognition.substrate.touchOpenQuestions(read: read.words, source: thought.id, epoch: epoch,
                        sparing: claim.evidence.filter { $0.source == "care" }.compactMap { UUID(uuidString: $0.id) },
                        movedBy: claim.evidence.first { $0.source == "exchange" }?.id, alsoHeardAs: run.thought.happenings, trusted: trusted)
                } catch is CognitiveWriteDiscarded {
                    return try await store.settleReading(thought.id, compared: false)
                }
            }
            let current = await cognition.substrate.forgettingEpochs().mind == epoch
            try await store.settleReading(thought.id, compared: current && read.complete && compared)
        } catch {
            nativeLog("MindStream: what %@ read is not compared with the open questions: %@", thought.id, error.localizedDescription)
        }
    }

    static func compareUncompared(cognition: NativeCognitionRuntime) async {
        let root = cognition.dataRoot
        do {
            let waiting = try await Attention.thoughts(dataRoot: root).filter { thought in
                thought.claims.contains { $0.claim == ExperienceStore.readClaim }
                    && !thought.claims.contains { $0.claim == ExperienceStore.comparedClaim || $0.claim == ExperienceStore.unavailableClaim }
            }
            guard !waiting.isEmpty else { return }
            for thought in waiting {
                try Task.checkCancellation()
                do {
                    guard let state = try await Attention.batch(thought.id, on: Attention.stream, dataRoot: root),
                          let run = try? thoughtRun(state.batch) else {
                        try await ExperienceStore.at(root).settleReading(thought.id, compared: false)
                        continue
                    }
                    await compare(thought, run: run, cognition: cognition)
                } catch { nativeLog("MindStream: could not recover reading %@: %@", thought.id, error.localizedDescription) }
            }
            await cognition.caresSourceChanged()
        } catch {
            nativeLog("MindStream: what thoughts read is not compared with the open questions: %@", error.localizedDescription)
        }
    }
}
