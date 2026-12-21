import Foundation
import SenseCore
import GRDB
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `MemoryStorage+Projections.swift` | Page regions, Today moments, projection hooks and pin-first reads for the user picture |

extension MemoryStorage {
    public enum PageProjection: Sendable, Hashable {
        case memories, graph, settings, moments

        var regions: [any DatabaseRegionConvertible] {
            switch self {
            case .memories:
                [SQLRequest<Row>(sql: """
                    SELECT id, content, persona_id, source, confidence, created_at, updated_at,
                           status, lifecycle, valid_from, valid_to, observed_at, evidence_json, metadata_json
                    FROM memories
                    """), SQLRequest<Row>(sql: "SELECT * FROM proposals"),
                 SQLRequest<Row>(sql: "SELECT * FROM presentation_answers"),
                 SQLRequest<Row>(sql: "SELECT content_hash FROM tombstones"),
                 SQLRequest<Row>(sql: "SELECT * FROM correction_occurrences"),
                 SQLRequest<Row>(sql: "SELECT * FROM correction_proposal_occurrences"),
                 SQLRequest<Row>(sql: "SELECT * FROM correction_ledger_state")]
            case .graph:
                [SQLRequest<Row>(sql: "SELECT * FROM kg_entities"), SQLRequest<Row>(sql: "SELECT * FROM kg_relationships")]
            case .settings:
                [SQLRequest<Row>(sql: "SELECT * FROM proposals"), SQLRequest<Row>(sql: "SELECT content_hash FROM tombstones")]
            case .moments:
                [SQLRequest<Row>(sql: "SELECT id, content, created_at, metadata_json, lifecycle FROM memories")]
            }
        }
    }

    public func observePage(_ projection: PageProjection, changed: @escaping @Sendable () async -> Void,
                            failed: @escaping @Sendable (String) async -> Void) async {
        let changes = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observation = DatabaseRegionObservation(tracking: projection.regions).start(in: dbPool,
            onError: { changes.continuation.finish(throwing: $0) },
            onChange: { _ in changes.continuation.yield(()) })
        defer { observation.cancel(); changes.continuation.finish() }
        changes.continuation.yield(())
        do {
            for try await _ in changes.stream {
                guard !Task.isCancelled else { return }
                await changed()
            }
        } catch {
            if !Task.isCancelled { await failed(error.localizedDescription) }
        }
    }

    public func moments(on day: Date, calendar: Calendar, text: @escaping @Sendable (String, String?) -> String) async throws
        -> (rows: [(id: String, at: Double, text: String)], total: Int, firstAt: Double?, unreadable: Bool) {
        guard let interval = calendar.dateInterval(of: .day, for: day) else {
            throw MemoryStorageError.databaseUnavailable("Today's calendar interval is unavailable.")
        }
        return try await dbPool.read { db in
            let words = DatabaseFunction("today_moment_text", argumentCount: 2, pure: true) { args in
                guard let content = String.fromDatabaseValue(args[0]) else {
                    throw MemoryStorageError.databaseUnavailable("A moment has no content.")
                }
                return text(content, String.fromDatabaseValue(args[1]))
            }
            let stamp = DatabaseFunction("today_moment_time", argumentCount: 1, pure: true) { args in
                NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(String.fromDatabaseValue(args[0]))?.timeIntervalSince1970
            }
            let live = DatabaseFunction("today_moment_live", argumentCount: 1, pure: true) { args in
                MemoryLifecycle.isRecallEligible(String.fromDatabaseValue(args[0]))
            }
            let identity = DatabaseFunction("today_is_moment", argumentCount: 2, pure: true) { args in
                let lane = String.fromDatabaseValue(args[0])
                let kind = String.fromDatabaseValue(args[1])
                return kind == MemoryMoments.kind || MemoryMoments.isMoment(lane: lane, kind: kind)
            }
            let functions = [words, stamp, live, identity]
            for function in functions { db.add(function: function) }
            defer { for function in functions { db.remove(function: function) } }
            let eligible = """
                FROM memories WHERE today_is_moment(
                    CASE json_type(metadata_json, '$.lane') WHEN 'text' THEN json_extract(metadata_json, '$.lane') END,
                    CASE json_type(metadata_json, '$.kind') WHEN 'text' THEN json_extract(metadata_json, '$.kind') END)
                  AND today_moment_live(lifecycle)
                """
            let selected = eligible + "\n" + """
                  AND today_moment_time(created_at) IS NOT NULL
                  AND julianday(created_at) >= julianday(?) AND julianday(created_at) < julianday(?)
                  AND today_moment_text(content, json_extract(metadata_json, '$.quote')) != ''
                """
            let args: StatementArguments = [NativeTimestampFormat.fractionalZulu(interval.start), NativeTimestampFormat.fractionalZulu(interval.end)]
            let counts = try Row.fetchOne(db, sql: "SELECT COUNT(*) AS total, MIN(today_moment_time(created_at)) AS first_at " + selected, arguments: args)
            guard let counts else { throw MemoryStorageError.databaseUnavailable("Today's moment count is unavailable.") }
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, today_moment_time(created_at) AS at, today_moment_text(content, json_extract(metadata_json, '$.quote')) AS text
                """ + "\n" + selected + " ORDER BY julianday(created_at) DESC, id DESC LIMIT 6", arguments: args)
            let unreadable = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 " + eligible + " AND today_moment_time(created_at) IS NULL)")
            guard let unreadable else { throw MemoryStorageError.databaseUnavailable("Today's moment timestamp status is unavailable.") }
            let moments: [(id: String, at: Double, text: String)] = rows.map { (id: $0["id"], at: $0["at"], text: $0["text"]) }
            return (moments, counts["total"], counts["first_at"], unreadable)
        }
    }

    public func attachUserMDGenerator(_ generator: UserMDGenerator) async {
        guard !projectionsClosed else { await generator.shutdown(); return }
        guard userMDGenerator !== generator else { return }
        let previous = self.userMDGenerator
        self.userMDGenerator = generator
        if let previous {
            let retirement = enqueueUserMDProjection { await previous.shutdown() }
            await retirement?.value
        }
        guard !projectionsClosed, self.userMDGenerator === generator else { return }
        if !replayedStartupUserProjection {
            replayedStartupUserProjection = true
            if !startupBoundEvictions.isEmpty { pokeUserMDRegen() }
        }
    }

    public func attachSpotlightHook(
        _ hook: @escaping @Sendable (StoredMemory, Bool) async -> Void
    ) {
        guard !projectionsClosed else { return }
        self.spotlightHook = hook
        if !replayedStartupSpotlightProjection {
            replayedStartupSpotlightProjection = true
            for evicted in startupBoundEvictions { pokeSpotlight(evicted) }
        }
    }

    public func attachKnowledgeGraphHook(
        _ hook: @escaping @Sendable (String) async -> Void
    ) {
        guard !projectionsClosed else { return }
        self.knowledgeGraphHook = hook
        if !replayedStartupKnowledgeGraphProjection {
            replayedStartupKnowledgeGraphProjection = true
            for evicted in startupBoundEvictions { pokeKnowledgeGraph(evicted.id) }
        }
    }

    func pokeUserMDRegen() {
        guard !projectionsClosed, let gen = userMDGenerator else { return }
        _ = enqueueUserMDProjection {
            do { try await gen.requestRegeneration() }
            catch { await self.recordUserProjectionFailure(error) }
        }
    }

    private func recordUserProjectionFailure(_ error: Error) {
        let dataRoot = path.deletingLastPathComponent().deletingLastPathComponent()
        RepairOwed.owe(dataRoot, id: "user-projection:" + UUID().uuidString, kind: .act, operation: "memory.user_projection",
            owner: "USER", words: "Regenerating the USER document could not be asked for: \(error)")
    }

    private func enqueueUserMDProjection(_ operation: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
        guard !projectionsClosed else { return nil }
        let prior = userMDProjectionTail
        let id = UUID()
        userMDProjectionID = id
        let task = Task {
            defer {
                if userMDProjectionID == id { userMDProjectionTail = nil; userMDProjectionID = nil }
            }
            await prior?.value
            await operation()
        }
        userMDProjectionTail = task
        return task
    }

    func pokeSpotlight(_ stored: StoredMemory) {
        guard let hook = spotlightHook else { return }
        _ = enqueueSpotlightProjection {
            guard let (current, removed) = await self.currentProjection(stored) else { return }
            await hook(current, removed)
        }
    }

    func enqueueSpotlightProjection<Result: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Result
    ) -> Task<Result, Error> {
        guard !projectionsClosed else { return Task { throw CancellationError() } }
        let prior = spotlightProjectionTail
        let id = UUID()
        spotlightProjectionID = id
        let task = Task {
            await prior?.value
            return try await operation()
        }
        spotlightProjectionTail = Task {
            defer {
                if spotlightProjectionID == id { spotlightProjectionTail = nil; spotlightProjectionID = nil }
            }
            _ = try? await task.value
        }
        return task
    }

    func pokeKnowledgeGraph(_ id: String) {
        guard let hook = knowledgeGraphHook else { return }
        enqueueKnowledgeGraphProjection {
            await hook(id)
        }
    }

    private func currentProjection(_ hint: StoredMemory) -> (StoredMemory, Bool)? {
        do {
            let current = try dbPool.read { db in
                try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [hint.id])
                    .map(Self.decodeMemory)
            }
            let now = Date()
            return current.map {
                ($0, !Self.projectionEligible($0) || !MemoryRecallScoring.hasStarted(validFrom: $0.validFrom, at: now))
            } ?? (hint, true)
        } catch {
            nativeLog("[memory] projection read failed for \(hint.id): \(error)")
            return nil
        }
    }

    func enqueueKnowledgeGraphProjection(_ operation: @escaping @Sendable () async -> Void) {
        guard !projectionsClosed else { return }
        let prior = knowledgeGraphProjectionTail
        let id = UUID()
        knowledgeGraphProjectionID = id
        knowledgeGraphProjectionTail = Task {
            defer {
                if knowledgeGraphProjectionID == id { knowledgeGraphProjectionTail = nil; knowledgeGraphProjectionID = nil }
            }
            await prior?.value
            await operation()
        }
    }

    public func shutdownProjections() async {
        projectionsClosed = true
        spotlightHook = nil
        knowledgeGraphHook = nil
        await userMDProjectionTail?.value
        await userMDGenerator?.shutdown()
        userMDGenerator = nil
        await spotlightProjectionTail?.value
        await knowledgeGraphProjectionTail?.value
    }

    public static let forgottenMemoryInvalidationReason = "memory_forgotten"

    static func publishMemoryChanges(_ ids: [String], at path: URL, removed: Bool = false, reason: String? = nil) async {
        guard let first = ids.first else { return }
        await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
            namespace: "memory-v2",
            stableID: ids.count == 1 ? first : "memory-v2",
            operation: removed ? .removed : .changed,
            canonicalLocator: path.standardizedFileURL.path,
            reason: reason ?? (removed ? "memory_projection_removed" : "memory_projection_changed"),
            touchedMemoryIDs: Set(ids)
        ))
    }

    private static func projectionEligible(_ stored: StoredMemory) -> Bool {
        stored.status == "active" && MemoryLifecycle.isRecallEligible(stored.lifecycle)
            && !metadataFlag(stored.metadata, pendingAdmissionKey)
            && MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: stored.validTo, at: Date())
    }

    func pokeProjectionHooks(_ rows: [StoredMemory], deleted: Bool = false, regenerateUserMD: Bool = true) async {
        guard !rows.isEmpty else { return }
        invalidateRecallCache()
        if regenerateUserMD {
            pokeUserMDRegen()
        }
        for row in rows {
            pokeSpotlight(row)
            pokeKnowledgeGraph(row.id)
        }
        await Self.publishMemoryChanges(rows.map(\.id), at: path,
                                        removed: deleted || rows.allSatisfy { !Self.projectionEligible($0) },
                                        reason: deleted ? Self.forgottenMemoryInvalidationReason : nil)
    }

    static func publishStartupBoundEvictions(
        _ evicted: [StoredMemory],
        memoryPath: URL
    ) {
        guard !evicted.isEmpty else { return }
        nativeLog("MemoryV2 bound: archived %d active overflow row(s) while opening %@",
              evicted.count, memoryPath.lastPathComponent)
        Task {
            await publishMemoryChanges(evicted.map(\.id), at: memoryPath, removed: true, reason: "memory_capacity_evicted_on_open")
        }
    }

    private static let userPictureSQL = """
        SELECT \(memoryProjectionColumns) FROM memories
        WHERE status = 'active' AND persona_id = ? AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)
            AND (json_type(metadata_json, '$.pinned') IS 'true') = ?
        """

    func userDocumentPins(persona: String) async throws -> [StoredMemory] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: Self.userPictureSQL + " ORDER BY created_at DESC", arguments: [persona, true])
                .map(Self.decodeMemoryProjection)
        }
    }

    public func userPromptCore(surface: String, rehearsing: Bool = false) async throws -> (facts: [String], established: Bool) {
        let now = Date()
        return try await dbPool.read { db in
            func visible(_ row: Row) throws -> StoredMemory? {
                let memory = try Self.decodeMemoryProjection(row)
                guard MemoryRecordDisclosurePolicy.classify(MemoryRecord(stored: memory), at: now)?
                    .permits(surface: surface, personaID: nil) == true else { return nil }
                if rehearsing, !MemoryDataProvenance.recorded(in: memory.metadata).isEmpty {
                    throw MemoryV2Error.underlying("Reading these facts requires live contact trust.")
                }
                return memory
            }
            let order = " ORDER BY COALESCE(json_extract(metadata_json, '$.pinned_order'), 0), created_at, id"
            let pins = try Row.fetchAll(db, sql: Self.userPictureSQL + order, arguments: [MemoryV2Defaults.personaID, true])
                .compactMap(visible)
            let facts = Array(UserMDGenerator.userFacts(dataRoot: self.dataRoot, memories: pins, now: now))
            if !facts.isEmpty { return (facts, true) }
            let others = try Row.fetchCursor(db, sql: Self.userPictureSQL, arguments: [MemoryV2Defaults.personaID, false])
            while let row = try others.next() {
                if let memory = try visible(row), UserMDGenerator.userFactText(memory, now: now) != nil { return ([], true) }
            }
            return ([], false)
        }
    }
}
