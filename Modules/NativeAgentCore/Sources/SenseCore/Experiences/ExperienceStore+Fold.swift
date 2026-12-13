import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ExperienceStore+Fold.swift` | Validates experience births and folds checked changes into readable rows, collecting each obligation's dated phases when asked |

extension ExperienceStore {
    static func projectionRows(_ db: Database) throws -> [Experience] {
        try fold(db, matching: """
            (experience.open OR experience.kind != 'thought') AND experience.id IN (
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
        public var histories: [String: JSONValue] = [:]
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

    static func foldReadable(_ db: Database, matching: String, arguments: StatementArguments = [],
                                     order: String = "experience.id", history: Bool = false) throws -> Folded {
        var folded = Folded()
        var current: Experience?
        var currentID: String?
        var owes: [String: [JSONValue]] = [:], outcomeAt: JSONValue = .null
        func step(_ key: String, _ phase: ObligationPhase, _ at: String, _ attempt: String?) {
            owes[key, default: []].append(.object(["phase": .string(phase.rawValue), "at": .string(at),
                                                   "attempt": attempt.map(JSONValue.string) ?? .null]))
        }
        func settle() {
            guard let current else { return }
            folded.experiences.append(current)
            if history { folded.histories[current.id] = .object(["owes": .object(owes.mapValues(JSONValue.array)), "outcome_at": outcomeAt]) }
        }
        for row in try Row.fetchAll(db, sql: """
            SELECT experience.id, experience.at AS born_at, born, updated_at, seq, event, event.at AS event_at FROM experience
            LEFT JOIN event ON event.experience_id = experience.id
            WHERE \(matching) ORDER BY \(order), event.seq
            """, arguments: arguments) {
            let id: String = row["id"]
            if currentID != id {
                settle()
                currentID = id
                current = nil
                owes = [:]
                outcomeAt = .null
                do {
                    let born = try birth(row)
                    current = born
                    if history, let at = row["born_at"] as String? {
                        for key in born.owes.keys.sorted() { if let owed = born.owes[key] { step(key, owed.phase, at, owed.attempt) } }
                        if born.outcome != nil { outcomeAt = .string(at) }
                    }
                } catch {
                    folded.unreadable.append(.init(id: id, at: (row["born_at"] as String?) ?? "", seq: 0,
                                                   cause: error))
                    continue
                }
            }
            guard var next = current else { continue }
            do {
                let change = try replay(row, into: &next)
                current = next
                if history, let at = row["event_at"] as String? {
                    switch change {
                    case .obligation(let key, let phase, let attempt, _)?: step(key, phase, at, attempt)
                    case .letGo(let key, _)?: step(key, .letGo, at, nil)
                    case .outcome?: outcomeAt = .string(at)
                    default: break
                    }
                }
            } catch {
                current = nil
                folded.unreadable.append(.init(id: id, at: (row["born_at"] as String?) ?? "", seq: row["seq"], cause: error))
            }
        }
        settle()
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
        do {
            change = try decoder.decode(Change.self, from: Data(event.utf8))
            _ = try apply(change, to: &experience)
        } catch let error as LawError { throw error } catch {
            throw LawError.unreadable(row["id"], row["seq"], decodeFailure(error))
        }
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
        case .outcome(let saved):
            let outcome = try saved.checked(for: experience.kind)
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
