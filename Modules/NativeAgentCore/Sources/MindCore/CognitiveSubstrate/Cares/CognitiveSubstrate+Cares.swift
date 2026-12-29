import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `CognitiveSubstrate+Cares.swift` | Presented cares, the nearest ones let go among them so the same matter is never held again as new, embedding sources, provenance-gated care judgments and durable merges; a settled change is published only once it is saved, and made again on a care that moved meanwhile; a movement of the agent's own is worked out aside and held once it is saved |

struct CognitiveCareMoved: Error {}

extension CognitiveSubstrate {
    static let detailedGrownCares = 6

    public func caresShown(for text: String) async throws -> [CognitiveCareLine] {
        guard configuration.enabled, !cares.isEmpty else { return [] }
        let seedOrder = Self.careSeedDefinitions.map { careSeedID($0.key) }
        let seeds = cares.values.filter { $0.origin == .seed }
            .sorted { (seedOrder.firstIndex(of: $0.id) ?? .max) < (seedOrder.firstIndex(of: $1.id) ?? .max) }
        let others = cares.values.filter { $0.origin != .seed && ($0.fadedAt == nil || $0.letGo != nil) }
        let cosines = try await careCosines(to: text, among: others, turn: nil)
        var ranked: [(care: CognitiveCare, cosine: Double)] = []
        for care in others {
            if let cosine = cosines?[care.id] { ranked.append((care, cosine)) }
        }
        ranked.sort {
            if $0.cosine != $1.cosine { return $0.cosine > $1.cosine }
            if $0.care.updatedAt != $1.care.updatedAt { return $0.care.updatedAt > $1.care.updatedAt }
            return $0.care.id.uuidString < $1.care.id.uuidString
        }
        let dropped = ranked.prefix(Self.detailedGrownCares).map(\.care).filter { $0.letGo != nil }
        ranked.removeAll { $0.care.letGo != nil }
        let detailed = seeds + ranked.prefix(Self.detailedGrownCares).map(\.care) + dropped
        var remaining = seeds.reduce(0) { $0 + Self.careUnderstanding($1).count }
        var titles: [CognitiveCareLine] = []
        for (care, _) in ranked.dropFirst(Self.detailedGrownCares) {
            let key = "c\(detailed.count + titles.count + 1)"
            let text = "(title only) " + care.about
            let cost = "\n[\(key)] \(text)".count
            guard cost <= remaining else { break }
            remaining -= cost
            titles.append(CognitiveCareLine(key: key, id: care.id, text: text))
        }
        return detailed.enumerated().map { index, care in
            let text = Self.careLineText(care, understanding: titles.isEmpty || care.origin != .seed)
            return CognitiveCareLine(key: "c\(index + 1)", id: care.id, text: text, questions: Self.careLineQuestions(care))
        } + titles
    }

    struct CareEmbeddingSource: Sendable, Equatable {
        let about: String
        let stance: String?
        let open: String?

        var lines: [String] { [about] + [stance, open].compactMap { $0 } }
        var text: String { lines.joined(separator: "\n") }
        func matches(_ other: Self) -> Bool { self == other || text == other.text }
    }

    static func careEmbeddingSource(_ care: CognitiveCare) -> CareEmbeddingSource {
        CareEmbeddingSource(about: care.about, stance: care.stance?.text, open: care.open)
    }

    static func careMemoryTexts(_ care: CognitiveCare) -> [String] {
        careEmbeddingSource(care).lines + care.questions.dropFirst().map(\.text)
    }

    static func careLineQuestions(_ care: CognitiveCare) -> [CognitiveCare.Question] {
        Array(care.questions.prefix(CognitiveCare.shownQuestions))
    }

    static func careOpenText(_ care: CognitiveCare) -> String {
        let shown = care.questions.prefix(CognitiveCare.shownQuestions), more = care.questions.count - shown.count
        guard care.questions.count > 1 else { return shown.first.map { " | open: \($0.told)" } ?? "" }
        return shown.enumerated().map { " | open \($0.offset + 1): \($0.element.told)" }.joined()
            + (more > 0 ? " | and \(more) more open" : "")
    }

    private static func careUnderstanding(_ care: CognitiveCare) -> String {
        care.story.last { $0.understood != nil }?.gist.map { " | understood: \($0)" } ?? ""
    }

    static func careLineText(_ care: CognitiveCare, understanding: Bool = true) -> String {
        if let gone = care.letGo {
            return "(let go \(MemoryDataProvenance.dayKey(gone.at))) \(care.about) | \(gone.note)"
        }
        return "(\(care.depth.rawValue)) \(care.about)"
            + (care.stance.map { " | stance: \($0.text)" } ?? "")
            + careOpenText(care)
            + (understanding ? careUnderstanding(care) : "")
    }


    func careProvenance(for event: CognitiveEvent, appAuthored: Bool) -> CognitiveCareProvenance {
        let turn = event.metadata["messageId"]?.stringValue ?? event.subject.id
        let source = "exchange:\(event.sessionId ?? "")/\(turn)"
        if let author = MessageAttribution.recorded(in: event.metadata) {
            let key = CognitiveCareProvenance.personKey(author.speakerKey)
            let trusted = author.trustedSpeaker(dependencies.trustedPeers([key]).contains(key))
            return CognitiveCareProvenance(speaker: key, trusted: trusted, appAuthored: appAuthored, source: source, at: event.occurredAt)
        }
        guard event.sourceClass == .imported else {
            return CognitiveCareProvenance(speaker: CognitiveCare.ownerKey, trusted: true,
                                           appAuthored: appAuthored, source: source, at: event.occurredAt)
        }
        if let sender = event.metadata[CognitiveCareProvenance.senderMetadataKey]?.stringValue {
            return CognitiveCareProvenance(speaker: CognitiveCareProvenance.personKey(sender), trusted: false,
                                           appAuthored: appAuthored, source: source, at: event.occurredAt)
        }
        let peer = CognitiveCareProvenance.personKey(Self.peerIdentity(metadata: event.metadata, dataRoot: conversationDataRoot)
            ?? Self.relationalSource(for: event).subjectLabel ?? "peer")
        return CognitiveCareProvenance(speaker: peer, trusted: dependencies.trustedPeers([peer]).contains(peer),
                                       appAuthored: appAuthored, source: source, at: event.occurredAt)
    }

    static func careQuestionsClosed(by judgment: CognitiveCareJudgment, on care: CognitiveCare, asking: String?) -> [CognitiveCare.Question] {
        guard case .existing = judgment.target else { return [] }
        let closing = judgment.closes || judgment.rests == true ? [judgment.closing].compactMap { $0 } : []
        let named = Set(closing + (asking == nil ? [] : judgment.folding ?? []))
        return care.questions.filter { question in named.contains(question.id) && asking.map { !question.sameWords(as: $0) } ?? true }
    }

    static func momentCareID(_ momentID: String, ordinal: Int) -> UUID {
        StableHash.sha256UUID(utf8: "\(momentID)|care|\(ordinal)")
    }

    func applyCareJudgments(_ judgments: [CognitiveCareJudgment], provenance: CognitiveCareProvenance,
                            generation: UInt64, stamp: CognitiveFoldStamp? = nil, momentID: String? = nil,
                            reflectionReceipt: CognitiveReflectionReceipt? = nil,
                            joinReflectionTakeaway: Bool = false, aside: Bool = false) async throws -> [UUID] {
        await waitForMaintenanceTransition()
        guard configuration.enabled, generation == caringAppraisalGeneration else {
            if reflectionReceipt != nil { throw CognitiveWriteDiscarded() }
            return []
        }
        if judgments.isEmpty {
            if var receipt = reflectionReceipt {
                receipt.careIntegrationPending = false
                reflectionReceipts[receipt.id] = receipt
                try await checkpointReflectionResultChecked(receipt)
            }
            return []
        }
        if let failure = carePeopleReadFailure, !CognitiveCareProvenance.independentPersonKey(provenance.speaker) {
            throw CognitiveCareNotSaved(detail: "the peer identity is unavailable: \(failure)")
        }
        var provenance = provenance
        provenance.speaker = CognitiveCareProvenance.personKey(provenance.speaker, aliases: carePersonAliases)
        if let receipt = reflectionReceipt {
            guard receipt.integrationEpoch == mindEpoch,
                  reflectionReceipts[receipt.id]?.careIntegrationPending == true else { throw CognitiveWriteDiscarded() }
        }
        let work = try careWork(judgments, provenance: provenance, stamp: stamp, momentID: momentID,
            joinReflectionTakeaway: joinReflectionTakeaway)
        if !aside { cares.merge(work.moved) { _, moved in moved } }
        return try await persistCareJudgments(work, provenance: provenance, generation: generation,
            stamp: stamp, momentID: momentID, reflectionReceipt: reflectionReceipt, aside: aside)
    }

    private typealias CareWork = (moved: [UUID: CognitiveCare], touched: [UUID], relived: [UUID], created: Int, refused: Int)

    private func careWork(_ judgments: [CognitiveCareJudgment], provenance: CognitiveCareProvenance,
                          stamp: CognitiveFoldStamp?, momentID: String?, joinReflectionTakeaway: Bool) throws -> CareWork {
        var touched: [UUID] = []
        var created = 0
        var refused = 0
        var relived: [UUID] = []
        func alreadyLived(_ id: UUID) -> Bool {
            guard let stamp, let care = cares[id] else { return false }
            return stamp.applied(legacy: care.lived, receipts: care.foldReceipts)
        }
        var moved: [UUID: CognitiveCare] = [:]
        func workingCare(_ id: UUID) -> CognitiveCare? {
            if let care = moved[id] { return care }
            guard let survivor = CognitiveCare.survivorID(for: id, among: cares) else { return nil }
            return moved[survivor] ?? cares[survivor]
        }
        for (ordinal, judgment) in judgments.enumerated() {
            if provenance.appAuthored, judgment.by.current != .agent { refused += 1; continue }
            if !provenance.trusted, judgment.by.current != .them { refused += 1; continue }
            let who = judgment.by.current == .them ? provenance.speaker : nil
            var care: CognitiveCare
            let target: CognitiveCareJudgment.Target
            if joinReflectionTakeaway, ordinal > 0, let first = touched.first, moved[first]?.origin != .seed {
                target = .existing(first)
            } else { target = judgment.target }
            switch target {
            case .existing(let id):
                guard let found = workingCare(id) else { refused += 1; continue }
                guard !alreadyLived(found.id) else { relived.append(found.id); continue }
                care = found
            case .new(let about, let between):
                guard provenance.trusted else { refused += 1; continue }
                let with = between && !provenance.appAuthored ? [provenance.speaker] : []
                let newID = momentID.map { Self.momentCareID($0, ordinal: ordinal) }
                    ?? (judgment.again == true ? judgment.move : nil) ?? dependencies.makeUUID()
                let name = MemoryStorage.sameWordsKey(String(about.prefix(CognitiveCare.aboutCharacters)))
                let original = moved[newID] ?? cares[newID] ?? cares.values.first(where: { $0.birthIDs?.contains(newID) == true })
                if let original {
                    guard let mine = workingCare(original.id) else {
                        throw CognitiveCareNotSaved(detail: "a merged care's survivor is missing or cyclic")
                    }
                    guard !alreadyLived(mine.id) else { relived.append(mine.id); continue }
                    care = mine
                } else if let gone = cares.values.first(where: { $0.letGo != nil && MemoryStorage.sameWordsKey($0.about) == name }),
                          let mine = workingCare(gone.id) {
                    care = mine
                } else {
                    care = CognitiveCare(
                        id: newID, about: about, with: with,
                        depth: .now, origin: .grown, createdAt: provenance.at, updatedAt: provenance.at)
                    created += 1
                }
            }
            guard care.letGo == nil || judgment.move != nil || judgment.by.current == .agent && judgment.acted == true else { refused += 1; continue }
            let current = care.story.last.map { provenance.at >= $0.at } ?? true
            let asks = provenance.trusted && current ? judgment.open : nil
            let closed = provenance.trusted && current ? Self.careQuestionsClosed(by: judgment, on: care, asking: asks) : []
            let closesGap = !closed.isEmpty && judgment.closes && judgment.open == nil
            var movement = CognitiveCare.Moment(at: provenance.at, moved: judgment.moved, by: judgment.by, who: who,
                                               felt: judgment.felt, note: judgment.note, source: provenance.source,
                                               closedGap: closesGap ? true : nil, answered: judgment.acted == true ? true : nil)
            movement.closed = closed.isEmpty ? nil : closed
            movement.move = judgment.move
            if !provenance.appAuthored, provenance.speaker == CognitiveCare.ownerKey {
                movement.sharedAt = judgment.shared?.at
            }
            if provenance.trusted, current {
                movement.understood = judgment.understood
            }
            care.record(movement) { care in
                care.questions.removeAll { closed.contains($0) }
                if let asks { care.ask(asks, outside: judgment.outside, at: provenance.at) }
            }
            if judgment.again == true, asks != nil, let question = care.questions.first, let move = judgment.move {
                care.again = .init(question: question.id, move: move)
            }
            if provenance.trusted, current, let stance = judgment.stance {
                Self.settleCareStance(stance, source: provenance.source, at: provenance.at, care: &care)
            }
            if provenance.trusted, care.letGo.map({ $0.source != provenance.source && $0.at < provenance.at }) ?? true { care.fadedAt = nil }
            if moved.updateValue(care, forKey: care.id) == nil { touched.append(care.id) }
        }
        return (moved, touched, relived, created, refused)
    }

    private func persistCareJudgments(_ work: CareWork, provenance: CognitiveCareProvenance,
                                      generation: UInt64, stamp: CognitiveFoldStamp?, momentID: String?,
                                      reflectionReceipt: CognitiveReflectionReceipt?, aside: Bool) async throws -> [UUID] {
        guard generation == caringAppraisalGeneration else { throw CognitiveWriteDiscarded() }
        let (touched, relived) = (work.touched, work.relived)
        let now = dependencies.now()
        if aside {
            var saving = work.moved
            let choosing = saving.values.contains { $0.again != nil && $0.again != cares[$0.id]?.again }
            if choosing {
                for var old in cares.values where old.again != nil && saving[old.id] == nil {
                    old.again = nil
                    saving[old.id] = old
                }
            }
            let ids = Array(saving.keys)
            let before = ids.map { cares[$0] }
            try await saveCares(ids, at: now, as: saving)
            guard generation == caringAppraisalGeneration else { throw CognitiveWriteDiscarded() }
            guard ids.map({ cares[$0] }) == before,
                  !choosing || !cares.values.contains(where: { $0.again != nil && saving[$0.id] == nil }) else {
                try await saveCares(ids, at: now)
                throw CognitiveCareMoved()
            }
            cares.merge(saving) { _, moved in moved }
        }
        var fields: [String: JSONValue] = [
            "cares": .array(touched.map { .string($0.uuidString) }),
            "created": .int(Int64(work.created)),
            "refused": .int(Int64(work.refused)),
            "trusted": .bool(provenance.trusted),
        ]
        TurnTraceBus.fireFromContext(kind: "mind.cares", payload: .object(fields), turn: nil)
        if let stamp {
            for id in touched {
                guard var care = cares[id] else { continue }
                if stamp.pending == nil {
                    care.lived = max(care.lived ?? 0, stamp.sequence)
                } else {
                    care.foldReceipts = stamp.recording(in: care.foldReceipts)
                }
                cares[id] = care
            }
        }
        let toSave = touched + relived.filter { !touched.contains($0) }
        if var receipt = reflectionReceipt {
            receipt.affectedCareIDs = toSave
            receipt.careIntegrationPending = false
            reflectionReceipts[receipt.id] = receipt
        }
        guard !toSave.isEmpty else {
            if let receipt = reflectionReceipt, let retained = reflectionReceipts[receipt.id] {
                try await checkpointReflectionResultChecked(retained)
            }
            return []
        }
        if !touched.isEmpty { markDirty(at: now) }
        var receiptID = UUID()
        if let momentID {
            let shared = Set(toSave).flatMap { cares[$0]?.story ?? [] }
                .filter { $0.source == provenance.source && $0.sharedAt != nil }
            if let at = shared.first?.sharedAt {
                fields["shared"] = .object([
                    "at": .double(at.timeIntervalSince1970),
                    "good": .int(Int64(shared.count(where: { $0.moved > 0 }))),
                    "hard": .int(Int64(shared.count(where: { $0.moved < 0 }))),
                ])
                receiptID = StableHash.sha256UUID(utf8: "cares.applied|\(momentID)")
            }
        }
        if !aside { try await saveCares(toSave, at: now) }
        await recordReceipt(kind: "cares.applied", payload: .object(fields), id: receiptID)
        guard generation == caringAppraisalGeneration else { throw CognitiveWriteDiscarded() }
        let selfChanges = toSave.filter { id in
            cares[id]?.story.contains {
                $0.stanceChange != nil && $0.source == provenance.source && $0.at == provenance.at
            } == true
        }
        do { try await settleLivedSelf(selfChanges, at: now) }
        catch {
            guard aside, let id = touched.first else { throw error }
            throw CognitiveCareMove.SelfFailure(id: id, detail: String(describing: error))
        }
        return touched
    }

    @discardableResult
    func settleCares(at now: Date, _ change: (inout [UUID: CognitiveCare], inout [String: CareNightSettlement]) -> [UUID]) async throws -> [UUID] {
        while true {
            let before = cares, nights = careNights ?? [:]
            var working = before, settled = nights
            let changed = Array(Set(change(&working, &settled)))
            let settles = settled != nights
            guard settles || !changed.isEmpty else { return [] }
            try await saveCares(changed, at: now, as: working, settling: settles ? settled : nil)
            guard changed.allSatisfy({ cares[$0] == before[$0] }), (careNights ?? [:]) == nights else { continue }
            for id in changed { cares[id] = working[id] }
            if settles { careNights = settled }
            if !changed.isEmpty { markDirty(at: now) }
            return changed
        }
    }

    func saveCares(_ ids: [UUID], at now: Date, as working: [UUID: CognitiveCare] = [:],
                   settling nights: [String: CareNightSettlement]? = nil) async throws {
        let epoch = mindEpoch
        guard !configuration.persistenceEnabled || store != nil else {
            throw CognitiveCareNotSaved(detail: CognitivePersistenceError.storeUnavailable.description, ids: ids)
        }
        var failure: Error?
        do {
            let companions = reflectionReceipts.values.filter {
                $0.careIntegrationPending == false && !Set($0.affectedCareIDs).isDisjoint(with: ids)
            }
            let saving = Set(ids + companions.flatMap(\.affectedCareIDs))
            let artifacts = try saving.compactMap { id -> CognitiveArtifactWrite? in
                guard let care = working[id] ?? cares[id] else { return nil }
                return CognitiveArtifactWrite(kind: "care", id: id, status: care.fadedAt == nil ? "live" : "faded",
                    score: min(1, abs(care.charge(at: now))), payload: try Self.careJSON(care))
            }
            let receipts = companions.map { CognitiveArtifactWrite(kind: "reflection_receipt", id: $0.id,
                status: $0.persistenceStatus, score: 0, payload: $0.toJSON()) }
            var effects = artifacts + receipts
            if let nights { effects.append(try careNightsArtifact(nights)) }
            if companions.contains(where: { reflectionDispositionClaims.contains($0.id) }) {
                effects += dispositionArtifacts(at: now)
            }
            try await persistArtifactTransition(epoch: epoch, artifacts: effects, at: now)
        } catch let discarded as CognitiveWriteDiscarded { throw discarded }
        catch { failure = error }
        try requireMindEpoch(epoch)
        for id in Set(ids) {
            await notingPersistence("artifact.care.\(id.uuidString)") { if let failure { throw failure } }
        }
        if let failure { throw CognitiveCareNotSaved(detail: "\(failure)", ids: ids) }
    }


    static func careJSON<T: Encodable>(_ value: T) throws -> JSONValue {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try JSONValue.parse(encoder.encode(value))
    }

    static func careDecoded<T: Decodable>(_ type: T.Type, _ value: JSONValue) -> T? {
        guard let data = try? value.serializedData(pretty: false) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: data)
    }


}
