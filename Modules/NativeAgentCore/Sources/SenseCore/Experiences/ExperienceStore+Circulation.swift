import Foundation
import GRDB
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ExperienceStore+Circulation.swift` | Publishes the checked open and recent experience view from the shared fold |

extension ExperienceStore {
    public func projection() async throws -> [Experience] {
        await drained()
        return try await committedProjection()
    }

    static func projectionStamps(at path: URL) -> ProjectionStamps? {
        guard let db = SnapshotTailOpLog.fileStamp(path), db != .absent,
              let wal = SnapshotTailOpLog.fileStamp(URL(fileURLWithPath: path.path + "-wal")) else { return nil }
        return ProjectionStamps(db: db, wal: wal)
    }

    func cachedCirculationIfValid(
        poolID: ObjectIdentifier,
        generation: UInt64,
        stamps: ProjectionStamps?
    ) -> ExperienceCirculation? {
        guard gap == nil, let stamps, let cached = cachedCirculation,
              cached.poolID == poolID,
              cached.generation == generation,
              cached.stamps == stamps else { return nil }
        return cached
    }

    func warmCirculation() throws -> ExperienceCirculation? {
        let pool = try database()
        return cachedCirculationIfValid(poolID: ObjectIdentifier(pool), generation: experienceGeneration,
                                        stamps: Self.projectionStamps(at: path))
    }

    func loadCirculation() throws -> ExperienceCirculation {
        let pool = try database()
        return try loadCirculation(pool: pool, poolID: ObjectIdentifier(pool), generation: experienceGeneration,
                                   preStamps: Self.projectionStamps(at: path))
    }

    private func loadCirculation(
        pool: DatabasePool,
        poolID: ObjectIdentifier,
        generation: UInt64,
        preStamps: ProjectionStamps?
    ) throws -> ExperienceCirculation {
        if let cached = cachedCirculationIfValid(poolID: poolID, generation: generation, stamps: preStamps) {
            return cached
        }
        let folded = try pool.read { try Self.foldCirculation($0) }
        let stamps = preStamps ?? ProjectionStamps(db: .absent, wal: .absent)
        let fresh = Self.makeCirculation(poolID: poolID, generation: generation, stamps: stamps, folded: folded)
        if gap == nil, opened === pool, experienceGeneration == generation,
           let preStamps, let postStamps = Self.projectionStamps(at: path), postStamps == preStamps {
            cachedCirculation = fresh
        }
        return fresh
    }

    private func loadCirculationAsync() async throws -> ExperienceCirculation {
        let pool = try database()
        let poolID = ObjectIdentifier(pool)
        let generation = experienceGeneration
        let preStamps = Self.projectionStamps(at: path)
        if let cached = cachedCirculationIfValid(poolID: poolID, generation: generation, stamps: preStamps) {
            return cached
        }
        let folded = try await pool.read { try Self.foldCirculation($0) }
        let stamps = preStamps ?? ProjectionStamps(db: .absent, wal: .absent)
        let fresh = Self.makeCirculation(poolID: poolID, generation: generation, stamps: stamps, folded: folded)
        if gap == nil, opened === pool, experienceGeneration == generation,
           let preStamps, let postStamps = Self.projectionStamps(at: path), postStamps == preStamps {
            cachedCirculation = fresh
        }
        return fresh
    }

    package func committedProjection() async throws -> [Experience] {
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        let circulation = try await loadCirculationAsync()
        if let first = circulation.unreadable.first { throw first.cause }
        return circulation.projection
    }

    private static func makeCirculation(
        poolID: ObjectIdentifier,
        generation: UInt64,
        stamps: ProjectionStamps,
        folded: Folded
    ) -> ExperienceCirculation {
        let projection = folded.experiences.sorted { ($0.updatedAt ?? $0.at) > ($1.updatedAt ?? $1.at) }
        let byID = Dictionary(uniqueKeysWithValues: folded.experiences.map { ($0.id, $0) })
        return ExperienceCirculation(
            poolID: poolID,
            generation: generation,
            stamps: stamps,
            projection: projection,
            open: folded.open,
            openByKind: Dictionary(grouping: folded.open, by: \.kind),
            byID: byID,
            unreadable: folded.unreadable
        )
    }

    private static func foldCirculation(_ db: Database) throws -> Folded {
        try foldReadable(db, matching: circulationSelection, order: "experience.at, experience.rowid", view: .circulation)
    }
}
