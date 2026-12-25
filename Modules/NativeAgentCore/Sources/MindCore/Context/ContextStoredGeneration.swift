import Synchronization
import Foundation
import HashTreeCollections
// Blueprint: | `ContextStoredGeneration.swift` | Immutable stored generation, source and atom rows and their indexes |

public struct ContextStoredSource: Codable, Equatable, Sendable {
    public let descriptor: ContextSourceDescriptor
    public let sourceHash: String
    public let health: ContextSourceHealth
    public let lastError: String?
    public let validFromGeneration: Int64
    public let validToGeneration: Int64?

    public init(
        descriptor: ContextSourceDescriptor,
        sourceHash: String,
        health: ContextSourceHealth,
        lastError: String?,
        validFromGeneration: Int64,
        validToGeneration: Int64?
    ) {
        self.descriptor = descriptor
        self.sourceHash = sourceHash
        self.health = health
        self.lastError = lastError
        self.validFromGeneration = validFromGeneration
        self.validToGeneration = validToGeneration
    }
}

public struct ContextStoredAtom: Codable, Equatable, Sendable {
    public let versionKey: String
    public let draft: ContextAtomDraft
    public let validFromGeneration: Int64
    public let validToGeneration: Int64?

    public init(
        versionKey: String,
        draft: ContextAtomDraft,
        validFromGeneration: Int64,
        validToGeneration: Int64?
    ) {
        self.versionKey = versionKey
        self.draft = draft
        self.validFromGeneration = validFromGeneration
        self.validToGeneration = validToGeneration
    }
}

public struct ContextStoredGeneration: Codable, Equatable, Sendable {
    public private(set) var generation: ContextGenerationRecord
    private var sourceIndex: TreeDictionary<ContextSourceID, [ContextStoredSource]>
    private var atomIndexByID: TreeDictionary<ContextAtomID, [ContextStoredAtom]>
    private var atomsBySource: TreeDictionary<ContextSourceID, [ContextStoredAtom]>
    private(set) var compiledSources: ContextCompiledSources
    private(set) var degradedCount: Int
    private var ordered: OrderedRows

    private final class OrderedRows: Sendable {
        let sources: Mutex<[ContextStoredSource]?>
        let atoms: Mutex<[ContextStoredAtom]?>

        init(sources: [ContextStoredSource]? = nil, atoms: [ContextStoredAtom]? = nil) {
            self.sources = Mutex(sources)
            self.atoms = Mutex(atoms)
        }
    }

    public var sources: [ContextStoredSource] {
        ordered.sources.withLock { cached in
            if let rows = cached { return rows }
            let ids = sourceIndex.keys.sorted { $0.rawValue.utf8.lexicographicallyPrecedes($1.rawValue.utf8) }
            let rows = ids.flatMap { sourceIndex[$0] ?? [] }
            cached = rows
            return rows
        }
    }

    public var atoms: [ContextStoredAtom] {
        ordered.atoms.withLock { cached in
            if let rows = cached { return rows }
            let ids = atomsBySource.keys.sorted { $0.rawValue.utf8.lexicographicallyPrecedes($1.rawValue.utf8) }
            let rows = ids.flatMap { atomsBySource[$0] ?? [] }
            cached = rows
            return rows
        }
    }

    public func sources(id: ContextSourceID) -> [ContextStoredSource] { sourceIndex[id] ?? [] }
    public func atoms(id: ContextAtomID) -> [ContextStoredAtom] { atomIndexByID[id] ?? [] }
    public func atoms(sourceID: ContextSourceID) -> [ContextStoredAtom] { atomsBySource[sourceID] ?? [] }

    package func containsAtom(owner: String, in ids: Set<ContextSourceID>? = nil, where matches: (ContextAtomDraft) -> Bool) -> Bool {
        func matchesSource(_ id: ContextSourceID) -> Bool {
            guard let source = compiledSources[id], source.descriptor.owner == owner else { return false }
            return source.atoms.contains(where: matches)
        }
        if let ids { return ids.contains(where: matchesSource) }
        return compiledSources.ids(owner: owner).contains(where: matchesSource)
    }

    public init(generation: ContextGenerationRecord, sources: [ContextStoredSource], atoms: [ContextStoredAtom],
                madeFrom: [String: String] = [:]) {
        self.generation = generation
        self.ordered = OrderedRows(sources: sources, atoms: atoms)
        sourceIndex = TreeDictionary(grouping: sources, by: \.descriptor.id)
        atomIndexByID = TreeDictionary(grouping: atoms, by: \.draft.id)
        atomsBySource = TreeDictionary(grouping: atoms, by: \.draft.sourceID)
        compiledSources = ContextCompiledSources()
        degradedCount = sources.filter { $0.health == .degraded }.count
        for source in sources {
            compiledSources[source.descriptor.id] = ContextCompiledSource(
                descriptor: source.descriptor, sourceHash: source.sourceHash,
                atoms: atomsBySource[source.descriptor.id]?.map(\.draft) ?? [])
        }
        compiledSources.madeFrom = madeFrom
    }

    mutating func keep(madeFrom: [String: String?]) {
        for (owner, stamp) in madeFrom { compiledSources.madeFrom[owner] = stamp }
    }

    mutating func markDegraded(_ id: ContextSourceID, error: String) {
        guard let source = sourceIndex[id]?.first else { return }
        if source.health != .degraded { degradedCount += 1 }
        sourceIndex[id] = [ContextStoredSource(descriptor: source.descriptor, sourceHash: source.sourceHash,
            health: .degraded, lastError: error, validFromGeneration: source.validFromGeneration,
            validToGeneration: source.validToGeneration)]
        ordered = OrderedRows()
    }

    mutating func apply(_ record: ContextGenerationRecord, sources: [ContextStoredSource], atoms: [ContextStoredAtom],
                        replaced: Set<ContextSourceID>) -> Set<ContextAtomID> {
        var removed = Set<ContextAtomID>()
        for id in replaced {
            if sourceIndex.removeValue(forKey: id)?.first?.health == .degraded { degradedCount -= 1 }
            compiledSources[id] = nil
            for atom in atomsBySource.removeValue(forKey: id) ?? [] {
                removed.insert(atom.draft.id)
                atomIndexByID.removeValue(forKey: atom.draft.id)
            }
        }
        let bySource = Dictionary(grouping: atoms, by: \.draft.sourceID)
        for source in sources {
            let id = source.descriptor.id
            sourceIndex[id] = [source]
            if source.health == .degraded { degradedCount += 1 }
            let entries = bySource[id] ?? []
            compiledSources[id] = ContextCompiledSource(descriptor: source.descriptor, sourceHash: source.sourceHash,
                atoms: entries.map(\.draft))
            atomsBySource[id] = entries
            for atom in entries { atomIndexByID[atom.draft.id] = [atom] }
        }
        generation = record
        ordered = OrderedRows()
        return removed
    }

    private enum CodingKeys: CodingKey { case generation, sources, atoms }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(generation: values.decode(ContextGenerationRecord.self, forKey: .generation),
            sources: values.decode([ContextStoredSource].self, forKey: .sources),
            atoms: values.decode([ContextStoredAtom].self, forKey: .atoms))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(generation, forKey: .generation)
        try values.encode(sources, forKey: .sources)
        try values.encode(atoms, forKey: .atoms)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generation == rhs.generation && (lhs.ordered === rhs.ordered ||
            (lhs.sources == rhs.sources && lhs.atoms == rhs.atoms))
    }
}
