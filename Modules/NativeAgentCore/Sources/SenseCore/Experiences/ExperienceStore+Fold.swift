import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ExperienceStore+Fold.swift` | One streaming fold for recorded experience, what the user came to know (an Inbox card marked read, or a delivery let go as read or answered, before that had its own event reads as known), dated obligation history and current open work |

extension ExperienceStore {
    static let circulationSelection = """
        experience.id IN (
            SELECT id FROM experience WHERE open
            UNION ALL
            SELECT id FROM (SELECT id FROM experience ORDER BY updated_at DESC LIMIT \(ExperienceCirculation.recent))
        )
        """

    enum FoldView { case records, history, circulation }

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
        var open: [Experience] = []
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
                             order: String = "experience.id", view: FoldView = .records,
                             consume: ((String, Experience) -> Void)? = nil) throws -> Folded {
        var folded = Folded()
        var current: RecordFold?
        var currentOpen = false
        var currentID: String?
        var owes: [String: [JSONValue]] = [:], outcomeAt: JSONValue = .null
        func step(_ key: String, _ phase: ObligationPhase, _ at: String, _ attempt: String?) {
            owes[key, default: []].append(.object(["phase": .string(phase.rawValue), "at": .string(at),
                                                   "attempt": attempt.map(JSONValue.string) ?? .null]))
        }
        func settle() {
            guard let value = current?.experience else { return }
            if let consume, let currentID { consume(currentID, value) }
            else { folded.experiences.append(value) }
            if currentOpen { folded.open.append(value) }
            if view == .history { folded.histories[value.id] = .object(["owes": .object(owes.mapValues(JSONValue.array)), "outcome_at": outcomeAt]) }
        }
        func reject(_ row: Row, id: String, seq: Int64, cause: any Error) {
            current = nil
            if view == .circulation, !currentOpen, (row["kind"] as String) == Experience.Kind.thought.rawValue {
                log("Closed thought read failed: %@", cause.localizedDescription)
            } else {
                folded.unreadable.append(.init(id: id, at: (row["born_at"] as String?) ?? "", seq: seq, cause: cause))
            }
        }
        let rows = try Row.fetchCursor(db, sql: """
            SELECT experience.id, experience.kind, experience.at AS born_at, experience.open AS is_open,
                   born, updated_at, seq, event, event.at AS event_at FROM experience
            LEFT JOIN event ON event.experience_id = experience.id
            WHERE \(matching) ORDER BY \(order), event.seq
            """, arguments: arguments)
        while let row = try rows.next() {
            let id: String = row["id"]
            if currentID != id {
                settle()
                currentID = id
                currentOpen = view == .circulation && (row["is_open"] as Int? ?? 0) != 0
                owes = [:]
                outcomeAt = .null
                do {
                    let born = try birth(row)
                    current = RecordFold(born)
                    if view == .history, let at = row["born_at"] as String? {
                        for key in born.owes.keys.sorted() { if let owed = born.owes[key] { step(key, owed.phase, at, owed.attempt) } }
                        if born.outcome != nil { outcomeAt = .string(at) }
                    }
                } catch {
                    reject(row, id: id, seq: 0, cause: error)
                    continue
                }
            }
            do {
                let change = try current?.replay(row)
                if view == .history, let at = row["event_at"] as String? {
                    switch change {
                    case .obligation(let key, let phase, let attempt, _, _)?: step(key, phase, at, attempt)
                    case .letGo(let key, _)?: step(key, .letGo, at, nil)
                    case .outcome?: outcomeAt = .string(at)
                    default: break
                    }
                }
            } catch {
                reject(row, id: id, seq: row["seq"], cause: error)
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

    struct RecordFold {
        var experience: Experience
        private let initialEvidenceCount: Int
        private var evidenceIndex: Set<Experience.Ref>?

        init(_ experience: Experience) {
            self.experience = experience
            initialEvidenceCount = experience.evidence.count
        }

        mutating func replay(_ row: Row) throws -> Change? {
            guard let event: String = row["event"] else { return nil }
            let change: Change
            do {
                change = try ExperienceStore.decoder.decode(Change.self, from: Data(event.utf8))
                _ = try apply(change, at: row["event_at"])
            } catch let error as LawError { throw error } catch {
                throw LawError.unreadable(row["id"], row["seq"], ExperienceStore.decodeFailure(error))
            }
            experience.sequence = row["seq"]
            return change
        }

        mutating func apply(_ change: Change, at: String?) throws -> Bool {
            let id = experience.id
            switch change {
            case .mailSummary(let index, let text):
                guard experience.happening?.addSummary(text, at: index) == true else { return false }
            case .cause(let cause):
                guard !experience.cause.contains(cause) else { return false }
                experience.cause.append(cause)
            case .face(let face):
                guard experience.face != face else { return false }
                experience.face = face
            case .evidence(let ref):
                if evidenceIndex == nil, experience.evidence.count - initialEvidenceCount >= 8 {
                    evidenceIndex = Set(experience.evidence)
                }
                let inserted = evidenceIndex?.insert(ref).inserted ?? !experience.evidence.contains(ref)
                guard inserted else { return false }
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
            case .known(let known):
                if var first = experience.known {
                    guard let reach = known.reach, reach.advances(first.reach) else { return false }
                    first.reach = reach
                    experience.known = first
                } else { experience.known = known }
            case .obligation(let key, let phase, let attempt, let evidence, let to):
                guard var obligation = experience.owes[key] else { throw LawError.unknownObligation(id, key) }
                switch obligation.phase.step(to: phase) {
                case .already: return false
                case .refused: throw LawError.refusedStep(id, key, obligation.phase, phase)
                case .allowed: break
                }
                guard phase == .reserved || obligation.attempt == attempt else { throw LawError.otherAttempt(id, key) }
                if let to {
                    guard phase == .dispatchStarted, obligation.to == Door.conversation("").address,
                          case .conversation(let session)? = Door(address: to), !session.isEmpty else { throw LawError.otherAttempt(id, key) }
                    obligation.to = to
                }
                (obligation.phase, obligation.attempt, obligation.evidence) = (phase, attempt, evidence)
                experience.owes[key] = obligation
            case .letGo(let key, let reason):
                guard var obligation = experience.owes[key] else { throw LawError.unknownObligation(id, key) }
                guard !obligation.phase.isSettled else { return false }
                (obligation.phase, obligation.reason) = (.letGo, reason)
                experience.owes[key] = obligation
            }
            let evidence: Experience.Known.Evidence? = switch change {
            case .progress(ForPerson.Reading.read.rawValue), .letGo(_, .read): .seen
            case .letGo(_, .answered): .answered
            default: nil
            }
            if let evidence, let at, experience.known == nil, experience.addressedTo.contains(ForPerson.person) {
                experience.known = .init(at: at, by: evidence)
            }
            return true
        }
    }
}
