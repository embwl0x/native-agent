import Foundation
import HashTreeCollections
import NativeAgentCore

// Blueprint: | `ContextProjectionSources.swift` | `ContextCompiledProjectionProvider`: derived sources, what each owner's were made from, those owed another reading, exclusions and checked publication |

public struct ContextTurnExclusion: Sendable {
    public var atomIDs: Set<ContextAtomID>
    public var unverified: [ContextDegradedSourceNotice]

    public init(atomIDs: Set<ContextAtomID> = [], unverified: [ContextDegradedSourceNotice] = []) {
        self.atomIDs = atomIDs
        self.unverified = unverified
    }
}

public struct ContextCompiledSources: Sendable {
    private var sources: TreeDictionary<ContextSourceID, ContextCompiledSource> = [:]
    private var owners: [String: TreeSet<ContextSourceID>] = [:]
    public internal(set) var madeFrom: [String: String] = [:]
    public internal(set) var owed: Set<ContextSourceID> = []

    public init() {}

    public internal(set) subscript(id: ContextSourceID) -> ContextCompiledSource? {
        get { sources[id] }
        set {
            if let old = sources[id], old.descriptor.owner != newValue?.descriptor.owner {
                owners[old.descriptor.owner]?.remove(id)
            }
            sources[id] = newValue
            if let newValue { owners[newValue.descriptor.owner, default: []].insert(id) }
        }
    }

    public func ids(owner: String) -> TreeSet<ContextSourceID> { owners[owner] ?? [] }
}

public struct ContextCompiledProjectionResult: Sendable, Equatable {
    public let changedSources: [ContextCompiledSource]
    public let removedSourceIDs: Set<ContextSourceID>
    public let verifiedSources: [ContextCompiledSource]
    public var checkedSourceIDs: Set<ContextSourceID>?
    public var madeFrom: String?
    public let sourceFailures: [ContextSourceID: String]
    public init(
        changedSources: [ContextCompiledSource],
        removedSourceIDs: Set<ContextSourceID> = [],
        sourceFailures: [ContextSourceID: String] = [:],
        verifiedSources: [ContextCompiledSource] = []
    ) {
        self.changedSources = changedSources
        self.removedSourceIDs = removedSourceIDs
        self.verifiedSources = verifiedSources.filter { sourceFailures[$0.descriptor.id] == nil }
        self.sourceFailures = sourceFailures
    }

    public init(owner: String, currentSources: [ContextCompiledSource],
                previousSources: ContextCompiledSources,
                sourceFailures: [ContextSourceID: String] = [:],
                verifiedSources: [ContextCompiledSource] = []) {
        self.verifiedSources = verifiedSources.filter { sourceFailures[$0.descriptor.id] == nil }
        self.sourceFailures = sourceFailures
        changedSources = currentSources.filter {
            previousSources[$0.descriptor.id]?.sourceHash != $0.sourceHash
        }
        let currentIDs = Set(currentSources.map(\.descriptor.id))
        removedSourceIDs = Set(previousSources.ids(owner: owner)).subtracting(currentIDs).subtracting(sourceFailures.keys)
    }

    public var isEmpty: Bool {
        changedSources.isEmpty && removedSourceIDs.isEmpty && sourceFailures.isEmpty
    }
}

public protocol ContextCompiledProjectionProvider: Sendable {
    var projectionIdentifier: String { get }

    var invalidationNamespaces: Set<String> { get }

    var invalidationSourceURL: URL? { get }

    var excludedSourceOwners: Set<String> { get }

    var readsAllAfterFailure: Bool { get }

    func verify(_ chosen: [ContextStoredAtom], in generation: ContextStoredGeneration,
                surface: ContextSurface) async -> ContextTurnExclusion
    func didDeliver(_ items: [ContextPacketItem]) async

    func isInvalidated(by change: DerivedSourceChange) -> Bool

    func compiledProjection(
        previousSources: ContextCompiledSources, touchedMemoryIDs: Set<String>?
    ) async throws -> ContextCompiledProjectionResult

    func didPublish(generation: ContextStoredGeneration, replacedSourceIDs: Set<ContextSourceID>?, previous: ContextStoredGeneration?)
}

public extension ContextCompiledProjectionProvider {
    var projectionIdentifier: String { String(reflecting: Self.self) }
    var excludedSourceOwners: Set<String> { [] }
    var readsAllAfterFailure: Bool { false }
    func verify(_ chosen: [ContextStoredAtom], in generation: ContextStoredGeneration,
                surface: ContextSurface) async -> ContextTurnExclusion { ContextTurnExclusion() }
    func didDeliver(_ items: [ContextPacketItem]) async {}

    func didPublish(generation: ContextStoredGeneration, replacedSourceIDs: Set<ContextSourceID>?, previous: ContextStoredGeneration?) {}

    func isInvalidated(by change: DerivedSourceChange) -> Bool {
        guard change.semantic, invalidationNamespaces.contains(change.namespace) else { return false }
        guard let invalidationSourceURL, let locator = change.canonicalLocator else { return true }
        return invalidationSourceURL.standardizedFileURL
            == URL(fileURLWithPath: locator).standardizedFileURL
    }
}
