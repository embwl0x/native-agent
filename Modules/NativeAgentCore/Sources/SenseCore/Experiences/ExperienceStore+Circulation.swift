import Foundation
import GRDB
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `ExperienceStore+Circulation.swift` | Publishes the checked open and recent experience view from the shared fold; one experience by its id |

extension ExperienceStore {
    public nonisolated func projection() async throws -> [Experience] {
        await drained()
        return try await committedProjection()
    }

    package nonisolated func committedProjection() async throws -> [Experience] {
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        let made = try await circulation()
        if let first = made.unreadable.first { throw first.cause }
        return made.projection
    }

    @concurrent public nonisolated func experience(_ id: String) async throws -> Experience? {
        if let hit = heldExperience(id) { return hit }
        return try await reading { try Self.fold($0, matching: "experience.id = ?", arguments: [id]).first }
    }

    func standing(_ id: String) throws -> Experience? {
        let pool = try database()
        if let hit = heldExperience(id) { return hit }
        return try pool.read { try Self.fold($0, matching: "experience.id = ?", arguments: [id]).first }
    }

    private nonisolated func heldExperience(_ id: String) -> Experience? {
        guard let kept = heldCirculation(), kept.unreadable.isEmpty else { return nil }
        return kept.projection.first { $0.id == id }
    }

    nonisolated func heldCirculation() -> ExperienceCirculation? {
        held.withLock { $0.gap == nil ? $0.circulation : nil }
    }

    @concurrent nonisolated func circulation() async throws -> ExperienceCirculation {
        try await opening()
        if let kept = heldCirculation() { return kept }
        let generation = held.withLock { $0.experiences }
        let made = ExperienceCirculation(try readRecorded { try Self.foldCirculation($0) })
        hold(since: generation) { $0.circulation = made }
        return made
    }

    private static func foldCirculation(_ db: Database) throws -> Folded {
        try foldReadable(db, matching: circulationSelection, order: "experience.at, experience.rowid", view: .circulation)
    }
}
