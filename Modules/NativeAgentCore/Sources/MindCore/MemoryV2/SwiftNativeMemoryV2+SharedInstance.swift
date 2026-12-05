import Dispatch
import Foundation
import SenseCore
import GRDB
import NativeAgentCore
import PersistenceCore
import Synchronization
import NativeAgentShared
// Blueprint: | `SwiftNativeMemoryV2+SharedInstance.swift` | Shared and explicit-root memory ownership, projections and canonical reads |

extension SwiftNativeMemoryV2 {
    public static func usesDefaultDataRoot(_ dataRoot: URL) -> Bool {
        canonicalRootIdentity(dataRoot)
            == canonicalRootIdentity(PersistenceCore.defaultDataRoot())
    }

    /// Return shared for the default root so production has one actor and store. Injected roots remain isolated; failed opens stay fail-closed and never borrow
    /// live user memory.
    public static func resolvedOwner(
        dataRoot: URL,
        alternateRootEmbedder: (any EmbeddingProvider)? = nil
    ) -> SwiftNativeMemoryV2 {
        guard !usesDefaultDataRoot(dataRoot) else { return .shared }
        let root = dataRoot.standardizedFileURL
        guard let storage = try? MemoryStorage(dataRoot: root) else {
            return SwiftNativeMemoryV2()
        }
        return SwiftNativeMemoryV2(
            embedder: alternateRootEmbedder ?? ManagedEmbeddingProvider(dataRoot: root),
            storage: storage
        )
    }

    /// Administrative access must use the exact canonical actor; unavailable shared storage cannot create a hookless second owner.
    @concurrent public static func resolvedStorage(dataRoot: URL) async throws -> MemoryStorage {
        if usesDefaultDataRoot(dataRoot) {
            guard let storage = await SwiftNativeMemoryV2.shared.underlyingStorage() else {
                throw MemoryV2Error.storageUnavailable
            }
            return storage
        }
        return try MemoryStorage(dataRoot: dataRoot.standardizedFileURL)
    }

    /// Attach USER.md to this actor's exact storage before returning its generator so launch and mutation hooks cannot split owners.
    public func bindUserMDGenerator(
        dataRoot: URL,
        personaRoot: URL? = nil
    ) async -> UserMDGenerator? {
        guard !memoryProjectionsStopped else { return nil }
        if let canonicalDataRoot,
           Self.canonicalRootIdentity(canonicalDataRoot) != Self.canonicalRootIdentity(dataRoot) { return nil }
        userProjectionBinding = (dataRoot, personaRoot)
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
        let generator = UserMDGenerator(
            storage: underlying,
            dataRoot: dataRoot,
            personaRoot: personaRoot
        )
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
        let indexer = try SwiftNativeKnowledgeGraphIndexer(memorySQLitePath: sqlitePath)
        try await indexer.rebuildMemoryDerivedGraphFromCanonicalStore(
            producing: try MemoryPolicyGate.knowledgeGraphEnabled(
                dataRoot: sqlitePath.deletingLastPathComponent().deletingLastPathComponent()
            )
        )
    }

    private static func canonicalRootIdentity(_ root: URL) -> String {
        root.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Unfiltered exact-ID authority lookup; never a recall path.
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

    /// The same read, with how long it took once this actor took it up, so a caller can tell waiting for the actor (it also computes
    /// embeddings) from the read itself.
    public func userPromptCoreTimed(surface: String, rehearsing: Bool = false) async throws -> (facts: [String], established: Bool, workNanoseconds: UInt64) {
        let entered = DispatchTime.now().uptimeNanoseconds
        if !rehearsing { try await ensureCanonicalAttachment() }
        guard let underlying = storage else { throw MemoryV2Error.storageUnavailable }
        let core = try await underlying.userPromptCore(surface: surface, rehearsing: rehearsing)
        return (core.facts, core.established, DispatchTime.now().uptimeNanoseconds &- entered)
    }

    /// The process-wide actor shares canonical SQLite and managed embeddings; failed real inference throws unless mock is explicitly configured. Attach
    /// Spotlight hooks to the same storage for all mutations.
    public static let shared = SwiftNativeMemoryV2(canonicalDataRoot: PersistenceCore.defaultDataRoot())

    /// Retry attachment on the same actor and canonical path. Failed opens never install substitute storage; the next read or Doctor repair can retry.
    internal func ensureCanonicalAttachment(preview: Bool = false) async throws {
        // Reading for a mind preview cannot initialize storage, migrations or projection hooks. An already attached owner remains the one reader.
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
        userProjectionBinding: (dataRoot: URL, personaRoot: URL?)?,
        projectionsEnabled: Bool
    ) throws -> (MemoryStorage, Task<Void, Never>) {
        let storage = try MemoryStorage(dataRoot: dataRoot)
        guard projectionsEnabled else { return (storage, Task {}) }
        let spotClient: any SpotlightIndexClient = SystemSpotlightIndexClient()
        let indexer = SwiftNativeMemoryIndexer(client: spotClient)
        let kgIndexer = try SwiftNativeKnowledgeGraphIndexer(memorySQLitePath: storage.path)
        SensesHub.shared.installMemoryProvenanceSink(storage)
        let ready = Task {
            if let binding = userProjectionBinding {
                await storage.attachUserMDGenerator(UserMDGenerator(
                    storage: storage, dataRoot: binding.dataRoot, personaRoot: binding.personaRoot
                ))
            }
            await storage.attachSpotlightHook { stored, deleted in
                do {
                    if deleted {
                        try await indexer.remove(id: stored.id)
                    } else {
                        try await indexer.indexRecord(id: stored.id, text: stored.content, kind: stored.status, validTo: stored.validTo)
                    }
                } catch {
                    await SwiftNativeMemoryIndexer.recordProjectionFailure(
                        "Canonical memory change committed; Spotlight \(deleted ? "removal" : "indexing") failed for \(stored.id): \(error)",
                        dataRoot: dataRoot, storage: storage)
                }
            }
            do {
                await storage.attachKnowledgeGraphHook { id in
                    // Read production policy per mutation; off retires the memory-derived graph, including rewritten or forgotten facts.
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
                // The graph production switch also gates startup backfill.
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

    /// Retain the attachment failure until the canonical store opens successfully.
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

    package func uniqueContextRecords(ids: [String]) async throws -> [String: MemoryRecord] {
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
                return try MemoryRecord(stored: MemoryStorage.decodeMemoryProjection(row))
            }
        }
    }
}

extension SwiftNativeMemoryV2 {
    public static func userCoreForBackground(dataRoot: URL) async throws -> [String] {
        try await resolvedOwner(dataRoot: dataRoot).userPromptCore(surface: "chat")
    }
}
