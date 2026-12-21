import Dispatch
import Foundation
import SenseCore
import GRDB
import NativeAgentCore
import PersistenceCore
import Synchronization
import NativeAgentShared
// Blueprint: | `MemoryStore+SharedInstance.swift` | Shared and explicit-root memory ownership, projections and canonical context records with validated roots |

extension MemoryStore {
    public static func usesDefaultDataRoot(_ dataRoot: URL) -> Bool {
        canonicalRootIdentity(dataRoot)
            == canonicalRootIdentity(PersistenceCore.defaultDataRoot())
    }

    public static func resolvedOwner(
        dataRoot: URL,
        alternateRootEmbedder: (any EmbeddingProvider)? = nil
    ) -> MemoryStore {
        guard !usesDefaultDataRoot(dataRoot) else { return .shared }
        let root = dataRoot.standardizedFileURL
        guard let storage = try? MemoryStorage(dataRoot: root) else {
            return MemoryStore()
        }
        return MemoryStore(
            embedder: alternateRootEmbedder ?? ManagedEmbeddingProvider(dataRoot: root),
            storage: storage
        )
    }

    @concurrent public static func resolvedStorage(dataRoot: URL) async throws -> MemoryStorage {
        if usesDefaultDataRoot(dataRoot) {
            guard let storage = await MemoryStore.shared.underlyingStorage() else {
                throw MemoryV2Error.storageUnavailable
            }
            return storage
        }
        return try MemoryStorage(dataRoot: dataRoot.standardizedFileURL)
    }

    public func bindUserMDGenerator(dataRoot: URL) async -> UserMDGenerator? {
        guard !memoryProjectionsStopped else { return nil }
        if let canonicalDataRoot,
           Self.canonicalRootIdentity(canonicalDataRoot) != Self.canonicalRootIdentity(dataRoot) { return nil }
        userProjectionBinding = dataRoot
        do { try await ensureCanonicalAttachment() }
        catch { emitDiagnostic("[MemoryV2] USER projection attachment failed: \(error)"); return nil }
        guard let underlying = storage else { return nil }
        guard !memoryProjectionsStopped else { return nil }
        let storagePath = underlying.path
        let storageDataRoot = storagePath
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard Self.canonicalRootIdentity(storageDataRoot)
            == Self.canonicalRootIdentity(dataRoot) else {
            return nil
        }
        let generator = UserMDGenerator(storage: underlying, dataRoot: dataRoot)
        await underlying.attachUserMDGenerator(generator)
        guard !memoryProjectionsStopped else { return nil }
        return generator
    }

    public func shutdownProjections() async {
        memoryProjectionsStopped = true
        if let storage { await storage.shutdownProjections() }
        await canonicalAttachmentReady?.value
    }

    public func reconcileKnowledgeGraphProjection() async throws {
        try await ensureCanonicalAttachment()
        guard let underlying = storage else {
            throw MemoryV2Error.storageUnavailable
        }
        let sqlitePath = underlying.path
        let indexer = try KnowledgeGraphIndexer(memorySQLitePath: sqlitePath)
        try await indexer.rebuildMemoryDerivedGraphFromCanonicalStore(
            producing: try MemoryPolicyGate.knowledgeGraphEnabled(
                dataRoot: sqlitePath.deletingLastPathComponent().deletingLastPathComponent()
            )
        )
    }

    private static func canonicalRootIdentity(_ root: URL) -> String {
        root.standardizedFileURL.resolvingSymlinksInPath().path
    }

    public func authorityRecord(id: String) async throws -> MemoryRecord? {
        try await ensureCanonicalAttachment()
        guard let underlying = storage else { throw MemoryV2Error.storageUnavailable }
        return try await underlying.memory(id: id).map(MemoryRecord.init(stored:))
    }

    public func userPromptCore(surface: String, preview: Bool = false) async throws -> [String] {
        try await ensureCanonicalAttachment(preview: preview)
        guard let underlying = storage else { throw MemoryV2Error.storageUnavailable }
        return try await underlying.userPromptCore(surface: surface, rehearsing: false).facts
    }

    public func userPromptCoreTimed(surface: String, rehearsing: Bool = false) async throws -> (facts: [String], established: Bool, workNanoseconds: UInt64) {
        let entered = DispatchTime.now().uptimeNanoseconds
        if !rehearsing { try await ensureCanonicalAttachment() }
        guard let underlying = storage else { throw MemoryV2Error.storageUnavailable }
        let core = try await underlying.userPromptCore(surface: surface, rehearsing: rehearsing)
        return (core.facts, core.established, DispatchTime.now().uptimeNanoseconds &- entered)
    }

    public static let shared = MemoryStore(canonicalDataRoot: PersistenceCore.defaultDataRoot())

    internal func ensureCanonicalAttachment(preview: Bool = false) async throws {
        if preview, storage == nil { throw MemoryV2Error.storageUnavailable }
        if let ready = canonicalAttachmentReady {
            await ready.value
            return
        }
        guard storage == nil, let dataRoot = canonicalDataRoot else { return }
        do {
            let (storage, ready) = try Self.sharedBackingStore(dataRoot: dataRoot, userProjectionBinding: userProjectionBinding,
                                                            projectionsEnabled: !memoryProjectionsStopped)
            self.storage = storage
            canonicalAttachmentReady = ready
            Self.sharedOpenFailureSlot.withLock { $0 = nil }
            await ready.value
        } catch {
            Self.sharedOpenFailureSlot.withLock {
                $0 = "\(dataRoot.appendingPathComponent("memory/memory.sqlite").path): \(error)"
            }
            throw error
        }
    }

    public func repairCanonicalAttachment() async throws {
        try await ensureCanonicalAttachment()
        guard let underlying = storage else { throw MemoryV2Error.storageUnavailable }
        _ = try await underlying.listMemories(persona: nil, status: nil, limit: 1)
        guard try await underlying.quickCheck() == ["ok"] else {
            throw MemoryV2Error.underlying("Canonical memory integrity check failed; the store was retained without rebuilding its graph.")
        }
        try await reconcileKnowledgeGraphProjection()
        Self.graphProjectionFailureSlot.withLock { $0 = nil }
    }

    private static func sharedBackingStore(
        dataRoot: URL,
        userProjectionBinding: URL?,
        projectionsEnabled: Bool
    ) throws -> (MemoryStorage, Task<Void, Never>) {
        let storage = try MemoryStorage(dataRoot: dataRoot)
        guard projectionsEnabled else { return (storage, Task {}) }
        let spotClient: any SpotlightIndexClient = SystemSpotlightIndexClient()
        let indexer = MemoryIndexer(client: spotClient)
        let kgIndexer = try KnowledgeGraphIndexer(memorySQLitePath: storage.path)
        SensesHub.shared.installMemoryProvenanceSink(storage)
        let ready = Task {
            if let binding = userProjectionBinding {
                await storage.attachUserMDGenerator(UserMDGenerator(storage: storage, dataRoot: binding))
            }
            await storage.attachSpotlightHook { stored, deleted in
                do {
                    if deleted {
                        try await indexer.remove(id: stored.id)
                    } else {
                        try await indexer.indexRecord(id: stored.id, text: stored.content, kind: MemoryKindStamp.kind(of: stored.metadata), validTo: stored.validTo)
                    }
                } catch {
                    await MemoryIndexer.recordProjectionFailure(
                        "Canonical memory change committed; Spotlight \(deleted ? "removal" : "indexing") failed for \(stored.id): \(error)",
                        dataRoot: dataRoot, storage: storage)
                }
            }
            do {
                await storage.attachKnowledgeGraphHook { id in
                    do {
                        let producing = try MemoryPolicyGate.knowledgeGraphEnabled(dataRoot: dataRoot)
                        try await kgIndexer.reconcileProjectionIfNeeded(producing: producing)
                        graphProjectionFailureSlot.withLock { $0 = nil }
                        try await kgIndexer.indexMemory(id, producing: producing)
                    } catch {
                        await kgIndexer.markProjectionDirty()
                        graphProjectionFailureSlot.withLock { $0 = String(describing: error) }
                        nativeLog("[MemoryV2] Knowledge Graph projection pending repair: %@", String(describing: error))
                    }
                }
            }
            await storage.enqueueKnowledgeGraphProjection {
                do {
                    if try MemoryPolicyGate.knowledgeGraphEnabled(dataRoot: dataRoot) {
                        try await kgIndexer.reconcileProjectionIfNeeded(producing: true)
                        graphProjectionFailureSlot.withLock { $0 = nil }
                    }
                } catch {
                    await kgIndexer.markProjectionDirty()
                    graphProjectionFailureSlot.withLock { $0 = String(describing: error) }
                    nativeLog("[MemoryV2] Knowledge Graph startup reconciliation pending repair: %@", String(describing: error))
                }
            }
        }
        return (storage, ready)
    }

    public static var sharedOpenFailure: String? {
        _ = shared
        return sharedOpenFailureSlot.withLock { $0 }
    }
    private static let sharedOpenFailureSlot = Mutex<String?>(nil)
    private static let graphProjectionFailureSlot = Mutex<String?>(nil)

    public static var graphProjectionFailure: String? {
        graphProjectionFailureSlot.withLock { $0 }
    }

    public func underlyingStorage() async -> MemoryStorage? {
        do { try await ensureCanonicalAttachment() }
        catch { emitDiagnostic("[MemoryV2] Canonical attachment failed: \(error)") }
        return storage
    }

    package struct ContextRecord: Sendable {
        package let record: MemoryRecord
        package let roots: [MemoryRoot]
        package let principals: [String]
    }

    package func uniqueContextRecords(ids: [String]) async throws -> [String: ContextRecord] {
        guard !ids.isEmpty else { return [:] }
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        let keys = String(decoding: try JSONEncoder().encode(ids.map(MemoryStorage.contextRecordID)), as: UTF8.self)
        return try await storage.dbPool.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT \(MemoryStorage.memoryProjectionColumns) FROM memories
                WHERE status = 'active' AND memory_context_id(id) IN (SELECT value FROM json_each(?))
                """, arguments: [keys])
            let groups = try Dictionary(grouping: rows) { row in MemoryStorage.contextRecordID(try row.decode(forColumn: "id")) }
            return try groups.compactMapValues { group in
                guard group.count == 1, let row = group.first else { return nil }
                let (memory, roots) = try MemoryStorage.decodeMemoryWithRoots(row)
                return ContextRecord(record: MemoryRecord(stored: memory), roots: roots,
                                     principals: MemoryDataProvenance.recorded(in: roots))
            }
        }
    }
}

extension MemoryStore {
    public static func userCoreForBackground(dataRoot: URL) async throws -> [String] {
        try await resolvedOwner(dataRoot: dataRoot).userPromptCore(surface: "chat")
    }
}
