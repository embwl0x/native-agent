import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `CognitiveSubstrate+Cares.swift` | Presented cares, embedding sources, provenance-gated care judgments and durable merges |

extension CognitiveSubstrate {
    static let maximumShownGrownCares = 6


    public func caresShown(for text: String) async throws -> [CognitiveCareLine] {
        guard configuration.enabled, !cares.isEmpty else { return [] }
        let seedOrder = Self.careSeedDefinitions.map { careSeedID($0.key) }
        let seeds = cares.values.filter { $0.origin == .seed }
            .sorted { (seedOrder.firstIndex(of: $0.id) ?? .max) < (seedOrder.firstIndex(of: $1.id) ?? .max) }
        let others = cares.values.filter { $0.origin != .seed && $0.fadedAt == nil }
        var chosen: [CognitiveCare] = []
        if let cosines = try await careCosines(to: text, among: others, turn: nil) {
            var scored: [(care: CognitiveCare, cosine: Double)] = []
            for care in others {
                if let cosine = cosines[care.id] { scored.append((care, cosine)) }
            }
            scored.sort { $0.cosine != $1.cosine ? $0.cosine > $1.cosine : $0.care.updatedAt > $1.care.updatedAt }
            chosen = scored.prefix(Self.maximumShownGrownCares).map(\.care)
        }
        return (seeds + chosen).enumerated().map { index, care in
            CognitiveCareLine(key: "c\(index + 1)", id: care.id, text: Self.careLineText(care))
        }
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
        careEmbeddingSource(care).lines
    }

    static func careLineText(_ care: CognitiveCare) -> String {
        "(\(care.depth.rawValue)) \(care.about)"
            + (care.stance.map { " | stance: \($0.text)" } ?? "")
            + (care.open.map { " | open: \($0)" } ?? "")
            + (care.story.last { $0.understood != nil }.flatMap(\.understood).map { " | understood: \($0)" } ?? "")
    }


    func careProvenance(for event: CognitiveEvent, appAuthored: Bool) -> CognitiveCareProvenance {
        let turn = event.metadata["messageId"]?.stringValue ?? event.subject.id
        let source = "exchange:\(event.sessionId ?? "")/\(turn)"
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

    static func momentCareID(_ momentID: String, ordinal: Int) -> UUID {
        StableHash.sha256UUID(utf8: "\(momentID)|care|\(ordinal)")
    }

    func applyCareJudgments(_ judgments: [CognitiveCareJudgment], provenance: CognitiveCareProvenance,
                            generation: UInt64, stamp: CognitiveFoldStamp? = nil, momentID: String? = nil,
                            reflectionReceipt: CognitiveReflectionReceipt? = nil,
                            joinReflectionTakeaway: Bool = false) async throws -> [UUID] {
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
        guard let birth = try await prepareCareBirths(judgments, provenance: provenance, generation: generation,
            momentID: momentID, reflectionReceipt: reflectionReceipt) else { return [] }
        guard generation == caringAppraisalGeneration else { throw CognitiveWriteDiscarded() }
        if let receipt = reflectionReceipt {
            guard receipt.integrationEpoch == mindEpoch,
                  reflectionReceipts[receipt.id]?.careIntegrationPending == true else { throw CognitiveWriteDiscarded() }
        }
        let changes = try applyPreparedCareJudgments(judgments, provenance: provenance, stamp: stamp, momentID: momentID,
            joinReflectionTakeaway: joinReflectionTakeaway, birth: birth)
        return try await persistCareJudgments(changes, provenance: provenance, generation: generation,
            stamp: stamp, momentID: momentID, reflectionReceipt: reflectionReceipt)
    }

    private typealias CareBirthVectors = (queries: [String: [Float]], inventory: [UUID: [Float]], epoch: String?)
    private typealias CareJudgmentChanges = (touched: [UUID], relived: [UUID], created: Int, refused: Int)

    private func prepareCareBirths(_ judgments: [CognitiveCareJudgment], provenance: CognitiveCareProvenance,
                                   generation: UInt64, momentID: String?, reflectionReceipt: CognitiveReflectionReceipt?) async throws
        -> CareBirthVectors? {
        let birthTexts = judgments.enumerated().flatMap { ordinal, judgment -> [String] in
            guard provenance.trusted, !provenance.appAuthored || judgment.by.current == .agent,
                  case .new(let about, _) = judgment.target else { return [] }
            if let momentID {
                let id = Self.momentCareID(momentID, ordinal: ordinal)
                if cares[id] != nil || cares.values.contains(where: { $0.birthIDs?.contains(id) == true }) { return [] }
            }
            return [about, CareEmbeddingSource(about: about, stance: judgment.stance?.text, open: judgment.open).text]
        }
        var birthQueries: [String: [Float]] = [:]
        var birthInventory: [UUID: [Float]] = [:]
        var birthEpoch: String?
        if !birthTexts.isEmpty {
            while true {
                let inventory = cares.values.sorted { $0.id.uuidString < $1.id.uuidString }
                guard let lookup = try await careVectorLookup(queries: birthTexts, among: inventory, turn: nil) else {
                    throw CognitiveCareNotSaved(detail: "the embedder is cold, a new care could not meet the agent's existing cares")
                }
                await waitForMaintenanceTransition()
                guard configuration.enabled, generation == caringAppraisalGeneration else {
                    if reflectionReceipt != nil { throw CognitiveWriteDiscarded() }
                    return nil
                }
                guard inventory == cares.values.sorted(by: { $0.id.uuidString < $1.id.uuidString }) else {
                    if reflectionReceipt != nil {
                        throw CognitiveCareNotSaved(detail: "care inventory changed during reflection preparation; retry its retained judgment")
                    }
                    continue
                }
                birthQueries = lookup.queries
                birthInventory = lookup.cares
                birthEpoch = lookup.epoch
                break
            }
        }
        return (birthQueries, birthInventory, birthEpoch)
    }

    private func applyPreparedCareJudgments(_ judgments: [CognitiveCareJudgment], provenance: CognitiveCareProvenance,
                                            stamp: CognitiveFoldStamp?, momentID: String?, joinReflectionTakeaway: Bool,
                                            birth: CareBirthVectors) throws -> CareJudgmentChanges {
        let (birthQueries, inventory, birthEpoch) = birth
        var birthInventory = inventory
        var touched: [UUID] = []
        var created = 0
        var refused = 0
        var relived: [UUID] = []
        func alreadyLived(_ id: UUID) -> Bool {
            guard let stamp, let care = cares[id] else { return false }
            return stamp.applied(legacy: care.lived, receipts: care.foldReceipts)
        }
        var workingCares = cares
        for (ordinal, judgment) in judgments.enumerated() {
            if provenance.appAuthored, judgment.by.current != .agent { refused += 1; continue }
            if !provenance.trusted, judgment.by.current != .them { refused += 1; continue }
            let who = judgment.by.current == .them ? provenance.speaker : nil
            var care: CognitiveCare
            var birthWords: String?
            let target: CognitiveCareJudgment.Target
            if joinReflectionTakeaway, ordinal > 0, let first = touched.first, workingCares[first]?.origin != .seed {
                target = .existing(first)
            } else { target = judgment.target }
            switch target {
            case .existing(let id):
                guard let survivor = CognitiveCare.survivorID(for: id, among: workingCares),
                      let found = workingCares[survivor] else { refused += 1; continue }
                guard !alreadyLived(survivor) else { relived.append(survivor); continue }
                care = found
            case .new(let about, let between):
                guard provenance.trusted else { refused += 1; continue }
                let with = between && !provenance.appAuthored ? [provenance.speaker] : []
                let newID = momentID.map { Self.momentCareID($0, ordinal: ordinal) } ?? dependencies.makeUUID()
                let original = workingCares[newID] ?? workingCares.values.first(where: { $0.birthIDs?.contains(newID) == true })
                if let original {
                    guard let survivor = CognitiveCare.survivorID(for: original.id, among: workingCares), let mine = workingCares[survivor] else {
                        throw CognitiveCareNotSaved(detail: "a merged care's survivor is missing or cyclic")
                    }
                    guard !alreadyLived(mine.id) else { relived.append(mine.id); continue }
                    care = mine
                    birthWords = about
                } else {
                    let inventory = Array(workingCares.values).sorted { $0.id.uuidString < $1.id.uuidString }
                    let comparison = VectorMath.CosineQuery(birthQueries[about])
                    let cosines = birthInventory.mapValues { comparison.score($0) }
                    let standing = Self.careMeaningStanding(cosines, among: inventory).filter {
                        Set($0.care.with) == Set(with) && (judgment.open == nil || $0.care.origin != .seed)
                    }
                    let matched = standing.max { (cosines[$0.care.id] ?? -1) < (cosines[$1.care.id] ?? -1) }?.care
                    let same = matched.flatMap { CognitiveCare.survivorID(for: $0.id, among: workingCares) }.flatMap { workingCares[$0] }
                    guard matched == nil || same != nil else {
                        throw CognitiveCareNotSaved(detail: "a meaning-matched care's survivor is missing or cyclic")
                    }
                    let nearest = inventory.max { (cosines[$0.id] ?? -1) < (cosines[$1.id] ?? -1) }
                    let deviations = VectorMath.standout(inventory.map { cosines[$0.id] ?? 0 })
                    let deviation = nearest.flatMap { found in inventory.firstIndex { $0.id == found.id }.flatMap { deviations[$0] } }
                    TurnTraceBus.fireFromContext(kind: "care.birth", payload: .object([
                        "about": .string(about), "nearest": nearest.map { .string($0.about) } ?? .null,
                        "deviation": deviation.map { $0.isFinite ? .double($0) : .string("infinity") } ?? .null,
                        "kept": .string(same == nil ? "new" : "moved"), "standing": .int(Int64(standing.count)),
                    ]), turn: nil)
                    if let same, let resident = workingCares[same.id] {
                        guard !alreadyLived(same.id) else { relived.append(same.id); continue }
                        care = resident
                        birthWords = about
                        if momentID != nil {
                            care.birthIDs = Array(Set((care.birthIDs ?? []) + [newID])).sorted { $0.uuidString < $1.uuidString }
                        }
                    } else {
                        care = CognitiveCare(
                            id: newID, about: about, with: with,
                            depth: .now, origin: .grown, createdAt: provenance.at, updatedAt: provenance.at)
                        created += 1
                    }
                }
            }
            let current = care.story.last.map { provenance.at >= $0.at } ?? true
            let closesGap = provenance.trusted && current && judgment.closes
                && care.open != nil && judgment.open == nil
            var movement = CognitiveCare.Moment(at: provenance.at, moved: judgment.moved, by: judgment.by, who: who,
                                               felt: judgment.felt, note: birthWords ?? judgment.note, source: provenance.source,
                                               closedGap: closesGap ? true : nil, answered: judgment.acted == true ? true : nil)
            if !provenance.appAuthored, provenance.speaker == CognitiveCare.ownerKey {
                movement.sharedAt = judgment.shared?.at
            }
            if provenance.trusted, current {
                movement.understood = judgment.understood.map { String($0.prefix(CognitiveCare.understoodCharacters)) }
            }
            care.record(movement) { care in
                if provenance.trusted, current {
                    if judgment.closes || judgment.rests == true { care.open = nil }
                    if let open = judgment.open, care.origin != .seed { care.open = String(open.prefix(CognitiveCare.openCharacters)) }
                }
            }
            if provenance.trusted, current, let stance = judgment.stance {
                Self.settleCareStance(stance, source: provenance.source, at: provenance.at, care: &care)
            }
            if provenance.trusted { care.fadedAt = nil }
            workingCares[care.id] = care
            if let birthEpoch {
                let source = Self.careEmbeddingSource(care)
                if let vector = birthQueries[source.text] {
                    birthInventory[care.id] = vector
                    careVectors[care.id] = (source, birthEpoch, vector)
                }
            }
            if !touched.contains(care.id) { touched.append(care.id) }
        }
        cares = workingCares
        return (touched, relived, created, refused)
    }

    private func persistCareJudgments(_ changes: CareJudgmentChanges, provenance: CognitiveCareProvenance,
                                      generation: UInt64, stamp: CognitiveFoldStamp?, momentID: String?,
                                      reflectionReceipt: CognitiveReflectionReceipt?) async throws -> [UUID] {
        guard generation == caringAppraisalGeneration else { throw CognitiveWriteDiscarded() }
        let (touched, relived, created, refused) = changes
        let now = dependencies.now()
        var fields: [String: JSONValue] = [
            "cares": .array(touched.map { .string($0.uuidString) }),
            "created": .int(Int64(created)),
            "refused": .int(Int64(refused)),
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
        try await saveCares(toSave, at: now)
        await recordReceipt(kind: "cares.applied", payload: .object(fields), id: receiptID)
        guard generation == caringAppraisalGeneration else { throw CognitiveWriteDiscarded() }
        let selfChanges = toSave.filter { id in
            cares[id]?.story.contains {
                $0.stanceChange != nil && $0.source == provenance.source && $0.at == provenance.at
            } == true
        }
        try await settleLivedSelf(selfChanges, at: now)
        return touched
    }

    func saveCares(_ ids: [UUID], at now: Date, as working: [UUID: CognitiveCare] = [:]) async throws {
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
            if companions.contains(where: { reflectionDispositionClaims.contains($0.id) }) {
                effects.append(CognitiveArtifactWrite(kind: "disposition", id: stableArtifactID("disposition"),
                    status: "current", score: (disposition.valence + 1) / 2, payload: dispositionArtifactPayload()))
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
