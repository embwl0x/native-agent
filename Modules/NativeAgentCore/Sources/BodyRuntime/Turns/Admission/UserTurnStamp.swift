import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `UserTurnStamp.swift` | The last verified user turn across doors, with the preceding instant held by the arriving turn |

public enum UserTurnStamp {
    struct Stamp: Codable, Equatable { var at: Double; var previous: Double?; var key: String; var door: String? }

    static func url(_ dataRoot: URL) -> URL { dataRoot.appendingPathComponent("cognition/user_turn.json") }

    static func read(_ dataRoot: URL) throws -> Stamp? {
        do { return try saved(dataRoot).read() }
        catch {
            unavailable(error)
            throw ToolFailureError("The conversation turn stamp is unreadable: \(error.localizedDescription). " + nextTurn,
                                   effects: .none, recovery: .repair)
        }
    }

    private static func saved(_ dataRoot: URL) -> Kept<Stamp?> {
        .at(url(dataRoot), empty: nil, form: .json { stamp in
            guard let stamp, stamp.at.isFinite, !stamp.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  stamp.previous.map({ $0.isFinite && $0 <= stamp.at }) ?? true else {
                throw ToolFailureError("The conversation turn stamp has invalid timestamps or identity.", effects: .none)
            }
        })
    }

    private static let nextTurn = "The next verified message from the user writes a fresh conversation turn stamp."

    private static func unavailable(_ error: any Error) {
        nativeLog("UserTurnStamp unavailable; original bytes preserved: %@", error.localizedDescription)
    }

    struct Visit: NativeAgentCore.TurnPart, Sendable {
        static let unset: Visit? = nil
        let id: String
        let door: String
        let previous: Date?
    }

    static func record(_ turn: inout Turn, door: String) {
        let at = Date().timeIntervalSince1970, key = turn.run
        let previous: Double?
        do {
            previous = try saved(turn.dataRoot).edit(.startOver) { stamp -> Double? in
                guard let old = stamp else { stamp = Stamp(at: at, previous: nil, key: key, door: door); return nil }
                guard old.key != key else { return old.previous }
                if at >= old.at {
                    stamp = Stamp(at: at, previous: old.at, key: key, door: door)
                    return old.at
                }
                if old.previous.map({ at > $0 }) ?? true { stamp?.previous = at }
                return nil
            }
        } catch {
            unavailable(error)
            previous = nil
        }
        turn[Visit.self] = Visit(id: turn.id, door: door, previous: previous.map { Date(timeIntervalSince1970: $0) })
    }

    static func visit(_ turn: Turn) -> Visit? {
        guard let visit = turn[Visit.self], visit.id == turn.id else { return nil }
        return visit
    }
}
