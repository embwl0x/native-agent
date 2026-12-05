import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `CognitiveSubstrate+Cares.swift` | Presented cares, provenance-gated care judgments and durable merges |

extension CognitiveSubstrate {
    static let maximumShownGrownCares = 6


    /// Warm embeddings only order candidates; interpretation names what moved. A cold model is not loaded for this read.
    public func caresShown(for text: String) async throws -> [CognitiveCareLine] {
        guard configuration.enabled, !cares.isEmpty else { return [] }
        let seedOrder = Self.careSeedKeys.map(careSeedID)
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

    static func careEmbeddingText(_ care: CognitiveCare) -> String {
        careMemoryTexts(care).joined(separator: "\n")
    }

    static func careMemoryTexts(_ care: CognitiveCare) -> [String] {
        [care.about] + [care.stance?.text, care.open].compactMap { $0 }
    }

    static func careLineText(_ care: CognitiveCare) -> String {
        "(\(care.depth.rawValue)) \(care.about)"
            + (care.stance.map { " | stance: \($0.text)" } ?? "")
            + (care.open.map { " | open: \($0)" } ?? "")
    }


    /// Use the persistence seam's out-of-band source and origin plus the user's trust. Message wording cannot establish provenance.
    func careProvenance(for event: CognitiveEvent, appAuthored: Bool) -> CognitiveCareProvenance {
        let turn = event.metadata["messageId"]?.stringValue ?? event.subject.id
        let source = "exchange:\(event.sessionId ?? "")/\(turn)"
        guard event.sourceClass == .imported else {
            return CognitiveCareProvenance(speaker: CognitiveCare.ownerKey, trusted: true,
                                           appAuthored: appAuthored, source: source, at: event.occurredAt)
        }
        let peer = CognitiveCareProvenance.personKey(Self.peerIdentity(metadata: event.metadata, dataRoot: conversationDataRoot)
            ?? Self.relationalSource(for: event).subjectLabel ?? "peer")
        return CognitiveCareProvenance(speaker: peer, trusted: dependencies.trustedPeers([peer]).contains(peer),
                                       appAuthored: appAuthored, source: source, at: event.occurredAt)
    }

    /// A new care's identity for a lived moment: derived from (moment, ordinal), so a refold finds the care its first fold created.
    static func momentCareID(_ momentID: String, ordinal: Int) -> UUID {
        StableHash.sha256UUID(utf8: "\(momentID)|care|\(ordinal)")
    }

    /// Reflection prepares both judgments before mutating either; its care effects and their done receipt share the owner's transaction.
    func applyCareJudgments(_ judgments: [CognitiveCareJudgment], provenance: CognitiveCareProvenance,
                            generation: UInt64, seq: UInt64? = nil, momentID: String? = nil,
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
        let changes = try applyPreparedCareJudgments(judgments, provenance: provenance, seq: seq, momentID: momentID,
            joinReflectionTakeaway: joinReflectionTakeaway, birth: birth)
        return try await persistCareJudgments(changes, provenance: provenance, generation: generation,
            seq: seq, momentID: momentID, reflectionReceipt: reflectionReceipt)
    }

    private typealias CareBirthVectors = (queries: [String: [Float]], inventory: [UUID: [Float]], epoch: String?)
    private typealias CareJudgmentChanges = (touched: [UUID], relived: [UUID], created: Int, refused: Int)

    private func prepareCareBirths(_ judgments: [CognitiveCareJudgment], provenance: CognitiveCareProvenance,
                                   generation: UInt64, momentID: String?, reflectionReceipt: CognitiveReflectionReceipt?) async throws
        -> CareBirthVectors? {
        // Resolve birth words once, before any mutation. A cold embedder leaves the whole appraisal owed, never half-applied. No suspension splits the moment's
        // in-memory care applications.
        let birthTexts = judgments.enumerated().flatMap { ordinal, judgment -> [String] in
            guard provenance.trusted, !provenance.appAuthored || judgment.by.current == .agent,
                  case .new(let about, _) = judgment.target else { return [] }
            if let momentID {
                let id = Self.momentCareID(momentID, ordinal: ordinal)
                if cares[id] != nil || cares.values.contains(where: { $0.birthIDs?.contains(id) == true }) { return [] }
            }
            return [about, ([about] + [judgment.stance?.text, judgment.open].compactMap { $0 }).joined(separator: "\n")]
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
                // Another moment may have moved the agent while embedding suspended. Match the inventory the agent actually holds when this one applies.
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
                                            seq: UInt64?, momentID: String?, joinReflectionTakeaway: Bool,
                                            birth: CareBirthVectors) throws -> CareJudgmentChanges {
        let (birthQueries, inventory, birthEpoch) = birth
        var birthInventory = inventory
        var touched: [UUID] = []
        var created = 0
        var refused = 0
        let livedBefore = cares.mapValues { $0.lived ?? 0 }
        // Cares this moment already moved (a refold): saved again, not moved.
        var relived: [UUID] = []
        func alreadyLived(_ id: UUID) -> Bool {
            guard let seq else { return false }
            return (livedBefore[id] ?? 0) >= seq
        }
        // Prepare on a local value: a corrupt donor discovered by a later judgment cannot leave half a reflection applied in the owner.
        var workingCares = cares
        for (ordinal, judgment) in judgments.enumerated() {
            // An app-authored prompt's words are the app's: only the agent's side counts.
            if provenance.appAuthored, judgment.by.current != .agent { refused += 1; continue }
            // An untrusted peer moves the agent only as what they said.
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
                    let cosines = birthInventory.mapValues { VectorMath.cosine(birthQueries[about], $0) }
                    let standing = Self.careMeaningStanding(cosines, among: inventory).filter {
                        Set($0.care.with) == Set(with) && (judgment.open == nil || $0.care.origin != .seed)
                    }
                    let matched = standing.max { (cosines[$0.care.id] ?? -1) < (cosines[$1.care.id] ?? -1) }?.care
                    // A donor's words still witness the meaning, but only its survivor can move. Fading alone remains reversible.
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
            // Older evidence joins the story; only the newest sets what is current.
            let current = care.story.last.map { provenance.at >= $0.at } ?? true
            let closesGap = provenance.trusted && current && judgment.closes
                && care.open != nil && judgment.open == nil
            var movement = CognitiveCare.Moment(at: provenance.at, moved: judgment.moved, by: judgment.by, who: who,
                                               felt: judgment.felt, note: birthWords ?? judgment.note, source: provenance.source,
                                               closedGap: closesGap ? true : nil, answered: judgment.acted == true ? true : nil)
            if !provenance.appAuthored, provenance.speaker == CognitiveCare.ownerKey {
                movement.sharedAt = judgment.shared?.at
            }
            care.record(movement) { care in
                if provenance.trusted, current {
                    if judgment.closes { care.open = nil }
                    if let open = judgment.open, care.origin != .seed { care.open = String(open.prefix(CognitiveCare.openCharacters)) }
                }
            }
            if provenance.trusted, current, let stance = judgment.stance {
                Self.settleCareStance(stance, source: provenance.source, at: provenance.at, care: &care)
            }
            if provenance.trusted { care.fadedAt = nil }
            workingCares[care.id] = care
            let embeddingText = Self.careEmbeddingText(care)
            if let vector = birthQueries[embeddingText], let birthEpoch {
                birthInventory[care.id] = vector
                careVectors[care.id] = (embeddingText, birthEpoch, vector)
            }
            if !touched.contains(care.id) { touched.append(care.id) }
        }
        cares = workingCares
        return (touched, relived, created, refused)
    }

    private func persistCareJudgments(_ changes: CareJudgmentChanges, provenance: CognitiveCareProvenance,
                                      generation: UInt64, seq: UInt64?, momentID: String?,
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
        if let seq {
            // Read, then write: `cares[id]?.lived = max(cares[id]?.lived …)` reads `cares` inside its own write access, which aborts at runtime.
            for id in touched {
                let prior = cares[id]?.lived ?? 0
                cares[id]?.lived = max(prior, seq)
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

    /// Writes these cares as they stand in RAM. A failed write leaves the care resident but not on disk, so what dedupes by a care's story saves it before it
    /// answers that something is already there.
    func saveCares(_ ids: [UUID], at now: Date) async throws {
        let epoch = mindEpoch
        guard !configuration.persistenceEnabled || store != nil else {
            throw CognitiveCareNotSaved(detail: CognitivePersistenceError.storeUnavailable.description, ids: ids)
        }
        var failure: Error?
        do {
            // Any care write carrying a reflection mutation carries ALL of that receipt's care effects and its done flag. Another writer cannot persist a care
            // while losing the receipt that dedupes it.
            let companions = reflectionReceipts.values.filter {
                $0.careIntegrationPending == false && !Set($0.affectedCareIDs).isDisjoint(with: ids)
            }
            let saving = Set(ids + companions.flatMap(\.affectedCareIDs))
            let artifacts = try saving.compactMap { id -> CognitiveArtifactWrite? in
                guard let care = cares[id] else { return nil }
                return CognitiveArtifactWrite(kind: "care", id: id, status: care.fadedAt == nil ? "live" : "faded",
                    score: min(1, abs(care.charge(at: now))), payload: try Self.careJSON(care))
            }
            // A survivor and the cares that became part of it are one durable transition, through the store's existing transaction owner.
            let receipts = companions.map { CognitiveArtifactWrite(kind: "reflection_receipt", id: $0.id,
                status: $0.persistenceStatus, score: 0, payload: $0.toJSON()) }
            var effects = artifacts + receipts
            if companions.contains(where: { reflectionDispositionClaims.contains($0.id) }) {
                effects.append(CognitiveArtifactWrite(kind: "disposition", id: stableArtifactID("disposition"),
                    status: "current", score: (disposition.valence + 1) / 2, payload: dispositionArtifactPayload(at: now)))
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
