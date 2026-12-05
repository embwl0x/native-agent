import Foundation
import GRDB
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ExperienceStore+Circulation.swift` | Cached circulation projections over committed experience and obligations |

extension ExperienceStore {
    /// A reader joins queued writes before publication; gaps invalidate projections without changing the producing reply.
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

    private struct FoldedCirculation: Sendable {
        var experiences: [Experience] = []
        var open: [Experience] = []
        var openByKind: [Experience.Kind: [Experience]] = [:]
        var openByBornClaim: [String: [Experience]] = [:]
        var openByBornDomain: [String: [Experience]] = [:]
        var unreadable: [Unreadable] = []
    }

    private static func makeCirculation(
        poolID: ObjectIdentifier,
        generation: UInt64,
        stamps: ProjectionStamps,
        folded: FoldedCirculation
    ) -> ExperienceCirculation {
        let projection = folded.experiences.sorted { ($0.updatedAt ?? $0.at) > ($1.updatedAt ?? $1.at) }
        let byID = Dictionary(uniqueKeysWithValues: folded.experiences.map { ($0.id, $0) })
        return ExperienceCirculation(
            poolID: poolID,
            generation: generation,
            stamps: stamps,
            projection: projection,
            open: folded.open,
            openByKind: folded.openByKind,
            openByBornClaim: folded.openByBornClaim,
            openByBornDomain: folded.openByBornDomain,
            byID: byID,
            unreadable: folded.unreadable
        )
    }

    private static func foldCirculation(_ db: Database) throws -> FoldedCirculation {
        var folded = FoldedCirculation()
        var current: Experience?
        var currentID: String?
        var currentOpen = false
        var currentBornClaims: Set<String> = []
        var currentBornDomain: String?
        func finalize() {
            guard let experience = current else { return }
            folded.experiences.append(experience)
            guard currentOpen else { return }
            folded.open.append(experience)
            folded.openByKind[experience.kind, default: []].append(experience)
            for claim in currentBornClaims {
                folded.openByBornClaim[claim, default: []].append(experience)
            }
            if let domain = currentBornDomain {
                folded.openByBornDomain[domain, default: []].append(experience)
            }
        }
        for row in try Row.fetchAll(db, sql: """
            SELECT experience.id, experience.at AS born_at, experience.open AS is_open, born, updated_at, seq, event
            FROM experience
            LEFT JOIN event ON event.experience_id = experience.id
            WHERE experience.id IN (
                SELECT id FROM experience WHERE open
                UNION ALL
                SELECT id FROM (SELECT id FROM experience ORDER BY updated_at DESC LIMIT 64)
            )
            ORDER BY experience.at, experience.rowid, event.seq
            """) {
            let id: String = row["id"]
            if currentID != id {
                finalize()
                currentID = id
                current = nil
                currentOpen = (row["is_open"] as Int? ?? 0) != 0
                currentBornClaims = []
                currentBornDomain = nil
                do {
                    let born = try birth(row)
                    current = born
                    currentBornClaims = Set(born.claims.map(\.claim))
                    currentBornDomain = born.outcome?.domain
                } catch {
                    folded.unreadable.append(.init(id: id, at: (row["born_at"] as String?) ?? "", seq: 0, cause: error))
                    continue
                }
            }
            guard var next = current else { continue }
            do {
                _ = try replay(row, into: &next)
                current = next
            } catch {
                current = nil
                folded.unreadable.append(.init(id: id, at: (row["born_at"] as String?) ?? "", seq: row["seq"], cause: error))
            }
        }
        finalize()
        return folded
    }
}
