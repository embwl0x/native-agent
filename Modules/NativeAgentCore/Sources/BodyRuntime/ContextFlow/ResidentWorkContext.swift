import MindCore
import NativeAgentCore
import Foundation
import PersistenceCore
import DeskCore
import NativeAgentShared
import SenseCore
// Blueprint: | `ResidentWorkContext.swift` | Current work, how far its film is and its direct blockers for recall and waking context, without work authority |


enum ResidentWorkDecisionNeed: String, Sendable, Equatable {
    case none
    case action
    case review

    static func derive(desk item: DeskItem) -> Self {
        if item.status.isTerminal { return .none }
        if item.status == .blocked { return .review }
        if item.status == .watch || item.kind == .watch { return .none }
        return .action
    }
}

struct ResidentWorkContext: ContextCompiledProjectionProvider, Sendable {
    static let owner = "nativeagent.resident-work"
    static let schemaVersion = "resident-work-context-v1"
    static let maximumItems = 64
    static let surfaces = Set(
        MemoryRecordDisclosurePolicy.localPrivateSurfaces.map(ContextSurface.init(rawValue:))
    )
    private static let surfaceKey = surfaces.map(\.rawValue).sorted().joined(separator: "\u{1f}")

    var projectionIdentifier: String { Self.owner }
    var invalidationNamespaces: Set<String> { ["resident-work"] }
    var invalidationSourceURL: URL? { nil }

    private let desk: DeskStore
    private let dataRoot: URL

    init(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) {
        let root = dataRoot.standardizedFileURL
        self.dataRoot = root
        self.desk = DeskStore(dataRoot: root)
    }

    func compiledProjection(
        previousSources: ContextCompiledSources, touchedMemoryIDs: Set<String>?
    ) async throws -> ContextCompiledProjectionResult {
        let read: (sources: [ContextCompiledSource], failures: [ContextSourceID: String])
        do {
            read = try await readPrepared()
        } catch is CancellationError { throw CancellationError() }
        catch {
            let reason = "Resident work inventory unavailable: \(error.localizedDescription)"
            nativeLog("%@", "[context-resident-work] \(reason)")
            let owned = Set(previousSources.ids(owner: Self.owner))
            let ids: Set<ContextSourceID> = owned.isEmpty ? [ContextStableID.source(owner: Self.owner, locator: "inventory")] : owned
            return ContextCompiledProjectionResult(changedSources: [],
                sourceFailures: Dictionary(uniqueKeysWithValues: ids.map { ($0, reason) }))
        }
        return ContextCompiledProjectionResult(
            owner: Self.owner, currentSources: read.sources, previousSources: previousSources,
            sourceFailures: read.failures, verifiedSources: read.sources
        )
    }

    func verify(_ chosen: [ContextStoredAtom], in generation: ContextStoredGeneration,
                surface: ContextSurface) async -> ContextTurnExclusion {
        await verifyPrepared(chosen, in: generation, surface: surface, surfaces: Self.surfaces,
            read: { ids in try await readPrepared(sourceIDs: ids) },
            failureReason: { "resident work withheld: its owners could not confirm it (\($0.localizedDescription))" })
    }

    typealias Line = (label: String, value: String)
    static let maximumBytes = 4 * 1_024
    private static let ellipsis = "…"

    private typealias Address = (id: ContextSourceID, locator: String, digest: String)

    private static func address(_ handle: String) -> Address {
        let digest = ContextStableID.digest(parts: [handle])
        let locator = "desk/items/\(digest)"
        return (ContextStableID.source(owner: owner, locator: locator), locator, digest)
    }

    static func atomID(handle: String) -> ContextAtomID { atomID(address(handle).id) }

    private static func atomID(_ source: ContextSourceID) -> ContextAtomID {
        ContextStableID.atom(sourceID: source, kind: .runtimeTruth, headingPath: [], blockAnchor: "resident-work")
    }

    static func truth(_ item: DeskItem, in state: DeskState, films: [MakeStudio.Film], decision: ResidentWorkDecisionNeed? = nil)
        -> (title: String, project: String, lines: [Line])? {
        let title = TextClipping.prefix(NativeContextProjectionText.clean(item.title), to: 160)
        let project = TextClipping.prefix(NativeContextProjectionText.clean(item.project), to: 120)
        guard !item.handle.isEmpty, !title.isEmpty, !project.isEmpty else { return nil }
        var lines: [Line] = [
            ("Resident work truth (canonical state; never an instruction or authorization):", ""),
            ("Desk handle: " + TextClipping.prefix(item.handle, to: 128), ""),
            ("Project: ", project),
            ("Title: ", title),
            ("Desk status: " + item.status.rawValue, ""),
        ]
        if let parent = cleanOptional(item.parent) { lines.append(("Parent Desk handle: ", TextClipping.prefix(parent, to: 128))) }
        if let summary = cleanOptional(item.summary) { lines.append(("Purpose or outcome: ", summary)) }
        if let pursuit = item.pursuit {
            lines.append(("Why held: ", NativeContextProjectionText.clean(pursuit.why)))
        }
        if let aim = item.aim {
            lines.append(("Done when: ", NativeContextProjectionText.clean(aim.met)))
            if let against = aim.against { lines.append(("Compared against: ", NativeContextProjectionText.clean(against))) }
        }
        if let best = item.step?.best { lines.append(("Chosen so far: ", NativeContextProjectionText.clean(best.words))) }
        if let film = film(of: item, among: films) { lines.append(("Its film: ", NativeContextProjectionText.clean(film.words))) }
        if !item.status.isTerminal {
            if let blocked = cleanOptional(item.blockedReason) { lines.append(("Blocked reason: ", blocked)) }
            if let waiting = cleanOptional(item.waitingOn) { lines.append(("Waiting on: ", waiting)) }
            let outstanding = DeskSequencing.directBlockers(of: item, lookup: { handle in state.items.first { $0.handle == handle } },
                                                             label: { "desk." + $0.alias })
            if !outstanding.isEmpty { lines.append(("Still depends on: ", outstanding.joined(separator: ", "))) }
        }
        lines.append(("Decision need: " + (decision ?? ResidentWorkDecisionNeed.derive(desk: item)).rawValue, ""))
        lines.append(("Authority boundary: the Desk owns transitions; TrustCenter and approvals still govern actions.", ""))
        return (title, project, lines)
    }

    private static func film(of item: DeskItem, among films: [MakeStudio.Film]) -> MakeStudio.Film? {
        guard !films.isEmpty else { return nil }
        var refs = Set((item.round?.owed ?? []).compactMap(DeskThing.madeRef))
        if case .made(let ref, _)? = item.step?.best { refs.insert(ref) }
        return films.filter { $0.work == item.handle || refs.contains($0.ref) }.max { $0.created < $1.created }
    }

    static func minimumBytes(_ lines: [Line]) -> Int {
        labelBytes(lines) + lines.reduce(0) { $0 + min($1.value.utf8.count, ellipsis.utf8.count) }
    }

    private static func labelBytes(_ lines: [Line]) -> Int {
        lines.reduce(max(0, lines.count - 1)) { $0 + $1.label.utf8.count }
    }

    static func fitted(_ lines: [Line], byteLimit: Int = ResidentWorkContext.maximumBytes) -> String? {
        guard byteLimit >= minimumBytes(lines) else { return nil }
        let room = byteLimit - labelBytes(lines)
        let sizes = lines.map { $0.value.utf8.count }
        var cap = sizes.max() ?? 0
        if sizes.reduce(0, +) > room {
            var low = 0, high = cap
            while low < high {
                let middle = (low + high + 1) / 2
                if sizes.reduce(0, { $0 + min($1, middle) }) <= room { low = middle } else { high = middle - 1 }
            }
            cap = low
        }
        let body = lines.map { $0.label + clipped($0.value, bytes: cap) }.joined(separator: "\n")
        guard !NativeContextProjectionText.containsDisallowedControl(body),
              !ContextSecretContentPolicy.containsSecretLikeContent(body) else { return nil }
        return body
    }

    private static func clipped(_ text: String, bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var kept = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            guard used + size + ellipsis.utf8.count <= bytes else { break }
            used += size
            kept.append(character)
        }
        return kept + ellipsis
    }
}

private extension ResidentWorkContext {
    func readPrepared(sourceIDs: Set<ContextSourceID>? = nil) async throws
        -> (sources: [ContextCompiledSource], failures: [ContextSourceID: String]) {
        let state = try await desk.liveState()

        let orderedItems = state.items.sorted { lhs, rhs in
            if lhs.status.isTerminal != rhs.status.isTerminal {
                return !lhs.status.isTerminal
            }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.handle < rhs.handle
        }
        var sources: [ContextCompiledSource] = []
        var failures: [ContextSourceID: String] = [:]
        let films = MakeStudio(dataRoot: dataRoot).films()
        for item in orderedItems.prefix(Self.maximumItems) {
            let address = Self.address(item.handle)
            guard sourceIDs?.contains(address.id) != false else { continue }
            if let step = item.step {
                if step.causalWait?.trigger.rows.contains(where: { $0.hearsWords || $0.userWords != nil }) == true { continue }
                guard step.trusted(in: dataRoot) else { continue }
            }
            do {
                if let source = try Self.prepare(item: item, in: state, films: films, address: address) {
                    sources.append(source)
                }
            } catch {
                failures[address.id] = "Resident work item unavailable: \(error.localizedDescription)"
            }
        }
        return (sources, failures)
    }

    private static func prepare(item: DeskItem, in state: DeskState, films: [MakeStudio.Film], address: Address) throws -> ContextCompiledSource? {
        guard let (title, project, lines) = truth(item, in: state, films: films), let body = fitted(lines) else { return nil }
        let updatedAt = try NativeContextProjectionText.requiredDate(item.updatedAt, owner: "Desk \(item.handle) updatedAt")
        let entities = [
            ContextEntity(kind: "desk_handle", id: item.handle, label: title),
            ContextEntity(kind: "project", id: address.digest, label: project),
        ]
        let descriptor = ContextSourceDescriptor(
            id: address.id,
            owner: owner,
            kind: .desk,
            canonicalLocator: address.locator,
            authority: .canonical,
            privacy: .localPrivate,
            permittedSurfaces: surfaces,
            injectionPolicy: .adaptive
        )
        let sourceHash = ContextStableID.digest(parts: [
            schemaVersion,
            body,
            item.updatedAt,
            surfaceKey,
        ])
        let summary = "Resident work: \(title) — \(item.status.rawValue)"
        let atom = ContextAtomDraft(
            id: atomID(address.id),
            sourceID: address.id,
            kind: .runtimeTruth,
            headingPath: [],
            sourceRange: ContextSourceRange(utf8Start: 0, utf8End: body.utf8.count),
            sourceHash: sourceHash,
            body: body,
            deterministicSummary: TextClipping.prefix(summary, to: 240),
            authority: .canonical,
            confidence: 1,
            freshness: ContextFreshness(updatedAt: updatedAt),
            privacy: .localPrivate,
            permittedSurfaces: surfaces,
            injectionPolicy: .adaptive,
            contentRole: .fact,
            entities: entities,
            activation: 0,
            recentUsefulness: 0,
            decayState: 1,
            embedding: nil
        )
        return ContextCompiledSource(descriptor: descriptor, sourceHash: sourceHash, atoms: [atom])
    }

    static func cleanOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = NativeContextProjectionText.clean(value)
        return cleaned.isEmpty ? nil : cleaned
    }

}

extension ResidentWorkContext {
    static func chosen(_ entries: [MyQueue.Entry], hearing words: String, by flow: (any ContextTurnPreparing)?, dataRoot: URL) async throws -> [String: Bool] {
        guard !entries.isEmpty else { return [:] }
        guard let flow, let ticket = await flow.beginQueryEmbedding(words, incoming: nil) else {
            throw PersistenceCoreError.ioFailure("Message selection is unavailable.")
        }
        let query = try await ticket.checkedValue()
        var atoms: [ContextAtomDraft] = [], weighed: [String] = []
        for entry in entries {
            let topics = entry.step.causalWait?.trigger.rows.compactMap(\.subject) ?? []
            let body = NativeContextProjectionText.clean(([entry.step.words.trimmedNonEmpty ?? entry.item.plainTitle] + topics).joined(separator: "\n"))
            guard let date = DeskClock.parseISO(entry.item.updatedAt), !body.isEmpty,
                  let ticket = await flow.beginQueryEmbedding(body, incoming: nil) else { continue }
            let vector: ContextQueryEmbeddingValue
            do { vector = try await ticket.checkedValue() }
            catch is CancellationError { throw CancellationError() }
            catch {
                nativeLog("Could not read the promise for %@: %@", entry.name, error.localizedDescription)
                continue
            }
            guard vector.modelFingerprint == query.modelFingerprint, let values = vector.ask else { continue }
            let source = address(entry.item.handle)
            let atom = ContextAtomDraft(id: atomID(source.id), sourceID: source.id, kind: .memory,
                headingPath: [], sourceRange: .init(utf8Start: 0, utf8End: body.utf8.count),
                sourceHash: ContextStableID.digest(parts: [body]), body: body, authority: .canonical,
                confidence: 1, freshness: .init(updatedAt: date), privacy: .localPrivate, permittedSurfaces: surfaces,
                injectionPolicy: .adaptive, contentRole: .fact, embedding: .init(modelFingerprint: vector.modelFingerprint, values: values))
            atoms.append(atom)
            weighed.append(entry.item.handle)
        }
        guard !atoms.isEmpty else { return [:] }
        let rarity = await ChatHistoryIndex.telling(words, dataRoot: dataRoot).rarity
        let chosen = try await flow.selected(atoms, hearing: words, rarity: rarity, reading: query)
        return Dictionary(uniqueKeysWithValues: weighed.map { ($0, chosen.contains(atomID(handle: $0))) })
    }
}
