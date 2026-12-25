import Synchronization
import MindCore
import NativeAgentCore
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryContext.swift` | `MemoryContext`: canonical records, untrusted-source entities, and the stamp of what the compiled memories were made from, so only what changed since is read |

private enum NativeMemoryContextProjectionLimits {
    static let maximumTextUTF8Bytes = 16 * 1_024
    static let maximumTagsPerRecord = 32
    static let maximumTagUTF8Bytes = 128
}

public final class MemoryAtomRecordIndex: Sendable {
    private let recordToAtom = Mutex<[String: ContextAtomID]>([:])

    func publish(_ generation: ContextStoredGeneration) {
        let records = Dictionary(generation.sources.compactMap { source -> (ContextSourceID, String)? in
            guard source.descriptor.owner == MemoryContext.owner,
                  let recordID = MemoryContext.recordID(inLocator: source.descriptor.canonicalLocator) else { return nil }
            return (source.descriptor.id, recordID)
        }, uniquingKeysWith: { first, _ in first })
        let mapping = Dictionary(generation.atoms.compactMap { atom -> (String, ContextAtomID)? in
            guard atom.validToGeneration == nil, let recordID = records[atom.draft.sourceID] else { return nil }
            return (recordID, atom.draft.id)
        }, uniquingKeysWith: { first, _ in first })
        recordToAtom.withLock { recordToAtom in
            recordToAtom = mapping
        }
    }

    func patch(_ ids: Set<ContextSourceID>, from old: ContextStoredGeneration, to new: ContextStoredGeneration) {
        recordToAtom.withLock { recordToAtom in
            for id in ids {
                if let source = old.sources(id: id).first, source.descriptor.owner == MemoryContext.owner,
                   let record = MemoryContext.recordID(inLocator: source.descriptor.canonicalLocator) {
                    recordToAtom.removeValue(forKey: record)
                }
                if let source = new.sources(id: id).first, source.descriptor.owner == MemoryContext.owner,
                   let record = MemoryContext.recordID(inLocator: source.descriptor.canonicalLocator),
                   let atom = new.atoms(sourceID: id).first {
                    recordToAtom[record] = atom.draft.id
                }
            }
        }
    }

    func atomID(forRecordID recordID: String) -> ContextAtomID? {
        let normalized = MemoryContext.normalizedRecordID(recordID)
        return recordToAtom.withLock { recordToAtom in recordToAtom[normalized] }
    }

    var count: Int {
        recordToAtom.withLock { recordToAtom in recordToAtom.count }
    }
}

struct MemoryContext: ContextCompiledProjectionProvider, Sendable {
    static let owner = "nativeagent.memory-v2"

    var projectionIdentifier: String { Self.owner }
    var invalidationNamespaces: Set<String> { ["memory-v2", "agent-trust"] }
    let invalidationSourceURL: URL?
    private let dataRoot: URL

    private let memory: MemoryStore
    private let provenanceIndex: MemoryAtomRecordIndex

    init(
        memory: MemoryStore = MemoryStore.shared,
        provenanceIndex: MemoryAtomRecordIndex,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) {
        self.memory = memory
        self.provenanceIndex = provenanceIndex
        self.dataRoot = dataRoot
        self.invalidationSourceURL = dataRoot.appendingPathComponent("memory/memory.sqlite")
            .standardizedFileURL
    }

    func isInvalidated(by change: DerivedSourceChange) -> Bool {
        guard change.semantic, invalidationNamespaces.contains(change.namespace) else { return false }
        let source = change.namespace == "agent-trust" ? dataRoot.appendingPathComponent("agents/peers.json") : invalidationSourceURL
        guard let source, let locator = change.canonicalLocator else { return true }
        return source.standardizedFileURL == URL(fileURLWithPath: locator).standardizedFileURL
    }

    private struct MadeFrom: Codable {
        let build: String
        let names: [String?]?
        let trust: String
        let revision: Int64
        let unread: [String]
    }

    func compiledProjection(
        previousSources: ContextCompiledSources, touchedMemoryIDs: Set<String>?
    ) async throws -> ContextCompiledProjectionResult {
        guard let storage = await memory.underlyingStorage() else { throw MemoryV2Error.storageUnavailable }
        let build = NativeAgentBuildIdentity.current.sourceContentID
        let names = Result { try MemoryRecallQueryExpansion.names(storeDirectory: dataRoot.appendingPathComponent("memory")) }
        let namesRead = (try? names.get()).map { [$0.agent, $0.user] }
        let made = previousSources.madeFrom[Self.owner].flatMap { try? JSONDecoder().decode(MadeFrom.self, from: Data($0.utf8)) }
            .flatMap { $0.build == build && $0.names == namesRead ? $0 : nil }
        let previousIDs = Set(previousSources.ids(owner: Self.owner))
        var principals: [ContextSourceID: Set<String>] = [:]
        for id in previousIDs { principals[id] = previousSources[id].map(Self.principals) }
        let owed = Set(made?.unread ?? []).union(previousSources.owed.intersection(previousIDs).compactMap {
            previousSources[$0].flatMap { Self.recordID(inLocator: $0.descriptor.canonicalLocator) }
        })

        let heldPrincipals = principals.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        var read = try await storage.contextReading(since: made?.revision, also: owed)
        var trust = MemoryDataProvenance.reading(dataRoot: dataRoot, read.records.map(\.metadata), principals: Array(heldPrincipals))
        if let made, made.trust != Self.fingerprint(trust, of: heldPrincipals) {
            read = try await storage.contextReading(since: nil)
            trust = MemoryDataProvenance.reading(dataRoot: dataRoot, read.records.map(\.metadata), principals: Array(heldPrincipals))
        }
        let prepared = try Self.prepareUnique(read.records, passages: read.passages, names: names, trust: trust)
        let selected = prepared.sources
        let failures = Dictionary(uniqueKeysWithValues: prepared.failures.map { (Self.sourceID($0.key), $0.value) })
        let checked = read.ids.map { Set($0.map(Self.sourceID)) }
        let removed = (checked?.intersection(previousIDs) ?? previousIDs).subtracting(selected.map(\.descriptor.id)).subtracting(failures.keys)
        for id in removed { principals[id] = nil }
        for source in selected { principals[source.descriptor.id] = Self.principals(source) }

        var result = ContextCompiledProjectionResult(
            changedSources: selected.filter { item in
                guard let previous = previousSources[item.descriptor.id] else { return true }
                return previous.sourceHash != item.sourceHash || previous.descriptor != item.descriptor
                    || previous.atoms.count != 1 || previous.atoms[0].embedding != item.atoms[0].embedding
                    || previous.atoms[0].passages != item.atoms[0].passages
            },
            removedSourceIDs: removed,
            sourceFailures: failures, verifiedSources: selected
        )
        result.checkedSourceIDs = checked
        let standing = Self.fingerprint(trust, of: principals.values.reduce(into: Set<String>()) { $0.formUnion($1) })
        result.madeFrom = try build.map { build in
            String(decoding: try Self.canonicalEncoder.encode(MadeFrom(build: build, names: namesRead, trust: standing,
                revision: read.revision, unread: prepared.failures.keys.sorted())), as: UTF8.self)
        }
        return result
    }

    private static func principals(_ source: ContextCompiledSource) -> Set<String> {
        Set(source.atoms.flatMap { $0.memoryRoots ?? [] }.flatMap(\.through)).subtracting([MemoryDataProvenance.unreadableRoots])
    }

    private static func fingerprint(_ trust: MemoryDataProvenance.TrustRead, of sources: Set<String>) -> String {
        ContextStableID.digest(parts: sources.sorted().flatMap { source in
            let principal = trust.principal(source)
            return [source, principal, String(trust.ownerTrusts(principal)), trust.sourceName(source) ?? "", trust.sourceName(principal) ?? "",
                    trust.doorName(source.hasPrefix("peer:") ? String(source.dropFirst(5)) : source) ?? ""]
        })
    }

    func verify(_ chosen: [ContextStoredAtom], in generation: ContextStoredGeneration,
                surface: ContextSurface) async -> ContextTurnExclusion {
        let atoms = chosen.compactMap { atom in
            generation.sources(id: atom.draft.sourceID).first { $0.descriptor.owner == Self.owner }
                .map { (atom, Self.recordID(inLocator: $0.descriptor.canonicalLocator)) }
        }
        guard !atoms.isEmpty else { return ContextTurnExclusion() }
        do {
            let ids = atoms.compactMap(\.1)
            let byID = try await memory.uniqueContextRecords(ids: ids)
            let trust = PeerDataTaint.readTrust(dataRoot, ids.flatMap { byID[$0]?.principals ?? [] })
            let staleProvenance = atoms.filter { atom, id in
                guard let id, let record = byID[id] else { return false }
                return !Self.provenanceMatches(record, atom: atom, trust: trust)
            }
            if !staleProvenance.isEmpty {
                await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
                    namespace: "agent-trust", stableID: "contacts", operation: .reconcile,
                    canonicalLocator: dataRoot.appendingPathComponent("agents/peers.json").standardizedFileURL.path,
                    reason: "memory_attribution_changed"))
            }
            let staleIDs = Set(staleProvenance.map(\.0.draft.id))
            let dropped = atoms.filter { atom, recordID in
                staleIDs.contains(atom.draft.id)
                    || Self.admittedDisclosure(recordID.flatMap { byID[$0]?.record },
                                               compiledAt: atom.draft.freshness.updatedAt, on: surface) == nil
            }
            let invalidDates = dropped.filter { _, id in
                guard let id, let record = byID[id]?.record else { return false }
                return NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(record.updatedAt) == nil || NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(record.createdAt) == nil
            }
            let pending = dropped.filter { $0.1.flatMap { byID[$0]?.record }.map(Self.pendingAdmission) == true }
            return ContextTurnExclusion(atomIDs: Set(dropped.map(\.0.draft.id)), unverified: pending.map {
                ContextDegradedSourceNotice(sourceID: $0.0.draft.sourceID, reason: "just saved; its check is still pending")
            } + invalidDates.map {
                ContextDegradedSourceNotice(sourceID: $0.0.draft.sourceID, reason: "its saved dates are unreadable; the memory needs repair")
            } + staleProvenance.map {
                ContextDegradedSourceNotice(sourceID: $0.0.draft.sourceID, reason: "who it came from changed; it is being read again")
            })
        } catch {
            return ContextTurnExclusion(atomIDs: Set(atoms.map(\.0.draft.id)), unverified: Set(atoms.map(\.0.draft.sourceID)).sorted().map {
                ContextDegradedSourceNotice(sourceID: $0, reason: "the memory store could not confirm them (\(error.localizedDescription))")
            })
        }
    }

    static func provenanceMatches(_ row: MemoryStore.ContextRecord, atom: ContextStoredAtom,
                                  trust: MemoryDataProvenance.TrustRead) -> Bool {
        let presented = MemoryRoot.ordered(row.roots.map { MemoryDataProvenance.presented($0, trust: trust) })
        let sources = Set(MemoryDataProvenance.steering(row.principals, trust: trust))
        return atom.draft.memoryRoots == presented
            && Set(atom.draft.entities.filter { $0.kind == "untrusted_source" }.map(\.label)) == sources
    }

    static func admittedDisclosure(_ record: MindCore.MemoryRecord?, compiledAt: Date,
                                   on surface: ContextSurface) -> MemoryDisclosureClassification? {
        let now = Date()
        guard let record, MemoryRecallScoring.hasStarted(validFrom: record.validFrom, at: now),
              NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(record.createdAt) != nil, isActive(record), !pendingAdmission(record), MemoryLifecycle.isRecallEligible(record.lifecycle),
              let version = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(record.updatedAt),
              version.timeIntervalSince(compiledAt) <= 0.001,
              let disclosure = MemoryRecordDisclosurePolicy.classify(record, at: now),
              disclosure.permits(surface: surface.rawValue, personaID: nil)
        else { return nil }
        return disclosure
    }

    static func pendingAdmission(_ record: MindCore.MemoryRecord) -> Bool {
        guard case .object(let extras)? = record.extras else { return false }
        return extras[MemoryStorage.pendingAdmissionKey] == .bool(true)
    }

    static func lessons(among ids: Set<ContextAtomID>, in generation: ContextStoredGeneration) -> Set<String> {
        Set(ids.compactMap { generation.atoms(id: $0).first }.filter { $0.draft.injectionPolicy == .withAct }.compactMap { atom in
            recordID(of: atom.draft, in: generation).map { KnowHow.mark($0, text: atom.draft.body) }
        })
    }

    static func recordID(of atom: ContextAtomDraft, in generation: ContextStoredGeneration) -> String? {
        generation.sources(id: atom.sourceID).first.flatMap { recordID(inLocator: $0.descriptor.canonicalLocator) }
    }

    static func recordID(inLocator locator: String) -> String? {
        ContextPersonaSourceNaming.memoryRecord(in: locator).map { String($0.id) }
    }

    func didPublish(generation: ContextStoredGeneration, replacedSourceIDs: Set<ContextSourceID>?, previous: ContextStoredGeneration?) {
        if let replacedSourceIDs, let previous {
            provenanceIndex.patch(replacedSourceIDs, from: previous, to: generation)
        } else {
            provenanceIndex.publish(generation)
        }
    }
}

private extension MemoryContext {
    static func prepareUnique(
        _ records: [StoredMemory],
        passages: [String: [MemoryPassage]],
        names: Result<MemoryRecallQueryExpansion.Names, any Error>,
        trust: MemoryDataProvenance.TrustRead
    ) throws -> (sources: [ContextCompiledSource], failures: [String: String]) {
        let grouped = Dictionary(grouping: records, by: { normalizedID($0.id) })
        var sources: [ContextCompiledSource] = []
        var failures: [String: String] = [:]
        for key in grouped.keys.sorted() {
            guard !key.isEmpty, let group = grouped[key], group.count == 1 else { continue }
            do {
                if let source = try prepare(group[0], passages: passages[group[0].id] ?? [], names: names, trust: trust) { sources.append(source) }
            } catch is CancellationError { throw CancellationError() }
            catch { failures[key] = "Memory projection unavailable: \(error.localizedDescription)" }
        }
        return (sources, failures)
    }

    static func prepare(
        _ stored: StoredMemory,
        passages: [MemoryPassage],
        names: Result<MemoryRecallQueryExpansion.Names, any Error>,
        trust: MemoryDataProvenance.TrustRead
    ) throws -> ContextCompiledSource? {
        let record = MindCore.MemoryRecord(stored: stored)
        let recordID = normalizedID(record.id)
        guard !recordID.isEmpty,
              recordID.utf8.count <= 512,
              !NativeContextProjectionText.containsDisallowedControl(recordID) else {
            return nil
        }

        let embeddingText = normalizedText(record.text)
        guard !embeddingText.isEmpty,
              embeddingText.utf8.count <= NativeMemoryContextProjectionLimits.maximumTextUTF8Bytes,
              !NativeContextProjectionText.containsDisallowedControl(embeddingText),
              !ContextSecretContentPolicy.containsSecretLikeContent(embeddingText) else {
            return nil
        }
        guard MemoryCandidateQuality.isDurableCandidate(text: embeddingText) else {
            return nil
        }

        let updatedAt = try NativeContextProjectionText.requiredDate(record.updatedAt, owner: "memory \(recordID) updatedAt")
        let roots = try MemoryRoot.ordered(MemoryRoot.roots(in: record.extras).map { MemoryDataProvenance.presented($0, trust: trust) })
        guard let first = roots.first else { throw MemoryRoot.Unreadable("memory \(recordID) has no roots") }
        let createdAt = try NativeContextProjectionText.requiredDate(first.at, owner: "memory \(recordID) first known")
        let recallSeedAt = try NativeContextProjectionText.requiredDate(
            record.extras?.objectValue?[MemoryBringBack.originKey] == nil ? first.at : record.createdAt, owner: "memory \(recordID) recall encoding")
        let tags = normalizedTags(record.tags)
        let person = MemoryPersonNames.read(metadata: record.extras, evidence: record.evidence, text: record.text)
        let body = presentationBody(
            embeddingText, person: person, record: record, maximumUTF8Bytes: NativeMemoryContextProjectionLimits.maximumTextUTF8Bytes
        )

        let correction = MemoryRecallScoring.isCorrection(record, tags: tags)
        let pinned = record.pinned == true
        let authority: ContextAuthority = correction
            ? .explicitCorrection
            : (pinned ? .canonical : .inferred)
        let atomKind: ContextAtomKind = correction ? .correction : .memory
        let personal = !correction && Self.personalKinds.contains(
            (record.memoryKind ?? MemoryRecallScoring.kind(of: record.extras) ?? "").lowercased())
        let contentRole: ContextContentRole = personal ? .personal : .memory
        guard let disclosure = MemoryRecordDisclosurePolicy.classify(
            personaID: record.personaId,
            status: record.status,
            lifecycle: record.lifecycle,
            tags: tags,
            metadata: record.extras
        ) else { return nil }
        let privacy: ContextPrivacy
        switch disclosure.privacy {
        case .localPrivate: privacy = .localPrivate
        case .trustedRemote: privacy = .trustedRemote
        case .publicSafe: privacy = .publicSafe
        }
        let surfaces = Set(disclosure.permittedSurfaces.map(ContextSurface.init(rawValue:)))
        guard !surfaces.isEmpty else { return nil }

        let locatorDigest = ContextStableID.digest(parts: [recordID])
        let locator = ContextPersonaSourceNaming.memoryLocator(for: recordID, personaName: disclosure.personaID)
        let sourceID = Self.sourceID(recordID)
        let descriptor = ContextSourceDescriptor(
            id: sourceID,
            owner: owner,
            kind: .memory,
            canonicalLocator: locator,
            authority: authority,
            privacy: privacy,
            permittedSurfaces: surfaces,
            injectionPolicy: .adaptive
        )
        let atomID = ContextStableID.atom(
            sourceID: sourceID,
            kind: atomKind,
            headingPath: [],
            blockAnchor: "memory-record"
        )

        var entities = [ContextEntity(
            kind: "memory_record",
            id: locatorDigest,
            label: record.memoryKind ?? record.layer ?? "memory"
        )]
        let acts = correction || pinned ? [] : KnowHow.acts(in: record).sorted()
        entities += acts.map { ContextEntity(kind: ContextEntity.actKind, id: $0, label: $0) }
        for source in MemoryDataProvenance.sources(in: record.extras, trust: trust) {
            entities.append(ContextEntity(kind: "untrusted_source", id: ContextStableID.digest(parts: [source]), label: source))
        }
        entities.append(ContextEntity(
            kind: authorityKind,
            id: correction ? "correction" : (pinned ? "pinned" : "adaptive"),
            label: correction ? "explicit correction" : (pinned ? "pinned memory" : "adaptive memory")
        ))
        if case .array(let values)? = record.extras?.objectValue?["context_topics"] {
            let names = try names.get()
            let identities = Set([names.agent, names.user].compactMap { $0 }.map(TextNormalization.lowercaseWords))
            for case .string(let topic) in values.prefix(8) {
                let clean = topic.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, clean.count <= 120, !identities.contains(TextNormalization.lowercaseWords(clean)) else { continue }
                entities.append(ContextEntity(
                    kind: ContextCorrectionScope.entityKind,
                    id: ContextStableID.digest(parts: [clean.lowercased()]),
                    label: clean
                ))
            }
        }
        let confidence = finite(record.confidence) ?? 1
        let importance = finite(record.importance) ?? 0
        let decayState: Double = 1
        let embedding: ContextEmbedding?
        if let epoch = stored.embeddingEpoch, !epoch.isEmpty,
           let vector = stored.embedding, !vector.isEmpty, vector.allSatisfy(\.isFinite) {
            embedding = ContextEmbedding(modelFingerprint: epoch, values: vector)
        } else {
            embedding = nil
        }
        let parts = passages.filter { $0.epoch == embedding?.modelFingerprint && $0.content == stored.content }
            .map { ContextPassage(text: normalizedText($0.text), embedding: ContextEmbedding(modelFingerprint: $0.epoch, values: $0.vector)) }
        let atom = try ContextAtomDraft(
            id: atomID,
            sourceID: sourceID,
            kind: atomKind,
            headingPath: [],
            sourceRange: ContextSourceRange(utf8Start: 0, utf8End: body.utf8.count),
            sourceHash: "",
            body: body,
            authority: authority,
            confidence: confidence,
            freshness: ContextFreshness(updatedAt: updatedAt, expiresAt: NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(record.validTo),
                createdAt: createdAt, recallSeedAt: recallSeedAt, startsAt: record.validFrom.flatMap(MemoryRecallScoring.parseTimestamp)),
            privacy: descriptor.privacy,
            permittedSurfaces: descriptor.permittedSurfaces,
            injectionPolicy: acts.isEmpty ? .adaptive : .withAct,
            contentRole: contentRole,
            entities: entities,
            memoryRoots: roots,
            triggers: tags,
            heard: MemoryRecallScoring.heard(in: record.evidence),
            personSpellings: person,
            activation: importance,
            recentUsefulness: 0,
            decayState: decayState
        ).sealed(embedding: embedding, passages: parts.isEmpty ? nil : parts)
        return ContextCompiledSource(
            descriptor: descriptor,
            sourceHash: atom.sourceHash,
            atoms: [atom]
        )
    }

    static let personalKinds: Set<String> = ["relationship", "lesson_origin"]

    static func isActive(_ record: MindCore.MemoryRecord) -> Bool {
        let status = record.status?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return status == nil || status == "active"
    }

    static func normalizedID(_ value: String) -> String {
        MemoryStorage.contextRecordID(value)
    }

    static func sourceID(_ normalizedID: String) -> ContextSourceID {
        ContextStableID.source(owner: owner, locator: "memory-v2/records/\(ContextStableID.digest(parts: [normalizedID]))")
    }

    static func normalizedTags(_ values: [String]?) -> [String] {
        let valid = (values ?? []).compactMap { raw -> String? in
            let value = raw.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !value.isEmpty,
                  value.utf8.count <= NativeMemoryContextProjectionLimits.maximumTagUTF8Bytes,
                  !NativeContextProjectionText.containsDisallowedControl(value) else {
                return nil
            }
            return value
        }
        return Array(Set(valid).sorted().prefix(NativeMemoryContextProjectionLimits.maximumTagsPerRecord))
    }

    static func presentationBody(
        _ text: String, person: [String]?, record: MindCore.MemoryRecord, maximumUTF8Bytes: Int
    ) -> String {
        let warning = MemorySenseProvenance.warning(in: record.extras)
        func day(_ raw: String?) -> String? {
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), value.utf8.count <= 64,
                  !NativeContextProjectionText.containsDisallowedControl(value), NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(value) != nil else { return nil }
            return String(value.prefix(10))
        }
        let from = day(record.validFrom), until = day(record.validTo), observed = day(record.observedAt)
        let fields = [
            from.map { "from " + $0 },
            until.map { "until " + $0 },
            observed.flatMap { $0 == from ? nil : "observed " + $0 },
        ].compactMap { $0 }
        let names = MemoryPersonNames.additionalNames(person, in: text, evidence: record.evidence)
        guard !fields.isEmpty || warning != nil || !names.isEmpty else { return text }
        let prefix = MemorySenseProvenance.presentation("", metadata: record.extras) + names
            + (fields.isEmpty ? "" : "[" + fields.joined(separator: ", ") + "]\n")
        let prefixBytes = prefix.utf8.count
        guard maximumUTF8Bytes >= prefixBytes else { return text }
        if text.utf8.count <= maximumUTF8Bytes - prefixBytes {
            return prefix + text
        }
        let suffix = "\n[Excerpt; full_content_chars=\(text.count)]"
        let afterPrefix = maximumUTF8Bytes - prefixBytes
        guard afterPrefix > suffix.utf8.count else { return text }
        let available = afterPrefix - suffix.utf8.count
        guard available > 0 else { return text }
        var excerpt = ""
        var bytes = 0
        for character in text {
            let size = String(character).utf8.count
            guard size <= available - bytes else { break }
            excerpt.append(character)
            bytes += size
        }
        return prefix + excerpt + suffix
    }

    static var canonicalEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }


}

extension MemoryContext {
    static func normalizedText(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let authorityKind = "memory_authority"

    static func isPinned(_ draft: ContextAtomDraft) -> Bool {
        draft.entities.contains { $0.kind == authorityKind && $0.id == "pinned" }
    }

    static func normalizedRecordID(_ value: String) -> String {
        normalizedID(value)
    }

    static func source(ofRecord id: String) -> ContextSourceID { sourceID(normalizedID(id)) }
}
