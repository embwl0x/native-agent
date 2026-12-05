import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ExperienceStore+Fold.swift` | Validates experience births and folds checked changes into readable rows |

extension ExperienceStore {
    static func projectionRows(_ db: Database) throws -> [Experience] {
        try fold(db, matching: """
            experience.id IN (
                SELECT id FROM experience WHERE open
                UNION ALL
                SELECT id FROM (SELECT id FROM experience ORDER BY updated_at DESC LIMIT 64)
            )
            """)
    }

    public struct Unreadable: Sendable {
        public let id: String
        public let at: String
        public let seq: Int64
        public let cause: any Error
        public var words: String { cause.localizedDescription }
    }

    public struct Folded: Sendable {
        public var experiences: [Experience] = []
        public var unreadable: [Unreadable] = []
    }

    public struct UnreadableBirth: Error, LocalizedError, Sendable {
        public let id: String
        public let detail: String
        public var errorDescription: String? { "Experience \(id)'s birth is unreadable: \(detail)." }
    }

    static func fold(_ db: Database, matching: String, arguments: StatementArguments = [],
                     order: String = "experience.id") throws -> [Experience] {
        let read = try foldReadable(db, matching: matching, arguments: arguments, order: order)
        if let first = read.unreadable.first { throw first.cause }
        return read.experiences
    }

    /// Every record that folds, and each one that does not, named by id with its cause; one bad record never hides the others.
    static func foldReadable(_ db: Database, matching: String, arguments: StatementArguments = [],
                                     order: String = "experience.id") throws -> Folded {
        var folded = Folded()
        var current: Experience?
        var currentID: String?
        for row in try Row.fetchAll(db, sql: """
            SELECT experience.id, experience.at AS born_at, born, updated_at, seq, event FROM experience
            LEFT JOIN event ON event.experience_id = experience.id
            WHERE \(matching) ORDER BY \(order), event.seq
            """, arguments: arguments) {
            let id: String = row["id"]
            if currentID != id {
                if let current { folded.experiences.append(current) }
                currentID = id
                current = nil
                do {
                    current = try birth(row)
                } catch {
                    folded.unreadable.append(.init(id: id, at: (row["born_at"] as String?) ?? "", seq: 0,
                                                   cause: error))
                    continue
                }
            }
            guard var next = current else { continue }
            do {
                _ = try replay(row, into: &next)
                current = next
            } catch {
                // The record stops at its first event that will not fold; a partial record is never handed on as whole.
                current = nil
                folded.unreadable.append(.init(id: id, at: (row["born_at"] as String?) ?? "", seq: row["seq"], cause: error))
            }
        }
        if let current { folded.experiences.append(current) }
        return folded
    }

    static func birth(_ row: Row) throws -> Experience {
        do {
            var birth = try decoder.decode(Experience.self, from: Data((row["born"] as String).utf8))
            birth.normalizeAddresses()
            birth.updatedAt = row["updated_at"]
            birth.sequence = 0
            return birth
        } catch {
            throw UnreadableBirth(id: row["id"], detail: decodeFailure(error))
        }
    }

    static func replay(_ row: Row, into experience: inout Experience) throws -> Change? {
        guard let event: String = row["event"] else { return nil }
        let change: Change
        do { change = try decoder.decode(Change.self, from: Data(event.utf8)) } catch {
            throw LawError.unreadable(row["id"], row["seq"], decodeFailure(error))
        }
        _ = try apply(change, to: &experience)
        experience.sequence = row["seq"]
        return change
    }

    static func decodeFailure(_ error: Error) -> String {
        guard let failure = error as? DecodingError else { return error.localizedDescription }
        func field(_ path: [any CodingKey]) -> String {
            var named = ""
            for key in path {
                if let index = key.intValue { named += "[\(index)]" } else { named += (named.isEmpty ? "" : ".") + key.stringValue }
            }
            return named.isEmpty ? "the record itself" : "field " + named
        }
        switch failure {
        case .keyNotFound(let key, let context): return field(context.codingPath + [key]) + " is missing"
        case .valueNotFound(let type, let context): return field(context.codingPath) + " is null where \(type) is required"
        case .typeMismatch(let type, let context): return field(context.codingPath) + " is not \(type): " + context.debugDescription
        case .dataCorrupted(let context): return field(context.codingPath) + " is unreadable: " + context.debugDescription
        @unknown default: return failure.localizedDescription
        }
    }

    /// Keep change admission and replay under one law.
    static func apply(_ change: Change, to experience: inout Experience) throws -> Bool {
        let id = experience.id
        switch change {
        case .cause(let cause):
            guard !experience.cause.contains(cause) else { return false }
            experience.cause.append(cause)
        case .face(let face):
            guard experience.face != face else { return false }
            experience.face = face
        case .evidence(let ref):
            guard !experience.evidence.contains(ref) else { return false }
            experience.evidence.append(ref)
        case .claim(let claim):
            guard !experience.claims.contains(claim) else { return false }
            experience.claims.append(claim)
        case .outcome(let outcome):
            guard experience.outcome != outcome else { return false }
            guard experience.outcome == nil else { throw LawError.secondOutcome(id) }
            experience.outcome = outcome
        case .progress(let progress):
            experience.progress = progress
        case .obligation(let key, let phase, let attempt, let evidence):
            guard var obligation = experience.owes[key] else { throw LawError.unknownObligation(id, key) }
            switch obligation.phase.step(to: phase) {
            case .already: return false
            case .refused: throw LawError.refusedStep(id, key, obligation.phase, phase)
            case .allowed: break
            }
            guard phase == .reserved || obligation.attempt == attempt else { throw LawError.otherAttempt(id, key) }
            (obligation.phase, obligation.attempt, obligation.evidence) = (phase, attempt, evidence)
            experience.owes[key] = obligation
        case .letGo(let key, let reason):
            guard var obligation = experience.owes[key] else { throw LawError.unknownObligation(id, key) }
            guard !obligation.phase.isSettled else { return false }
            (obligation.phase, obligation.reason) = (.letGo, reason)
            experience.owes[key] = obligation
        }
        return true
    }
}
