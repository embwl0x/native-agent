import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `UserTurnStamp.swift` | Verified-user turn stamps with checked locked writes |

public enum UserTurnStamp {
    struct Stamp: Codable { var at: Double; var previous: Double?; var key: String; var door: String? }

    static func url(_ dataRoot: URL) -> URL { dataRoot.appendingPathComponent("cognition/user_turn.json") }

    static func read(_ dataRoot: URL) throws -> Stamp? {
        do { return try readSaved(dataRoot) }
        catch {
            unavailable(dataRoot, error)
            throw ToolFailureError("The conversation turn stamp is unreadable: \(error.localizedDescription). " + nextTurn,
                                   effects: .none, recovery: .repair)
        }
    }

    private static func readSaved(_ dataRoot: URL) throws -> Stamp? {
        let data: Data
        do { data = try Data(contentsOf: url(dataRoot)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        let stamp = try JSONDecoder().decode(Stamp.self, from: data)
        guard stamp.at.isFinite, !stamp.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              stamp.previous.map({ $0.isFinite && $0 <= stamp.at }) ?? true else {
            throw ToolFailureError("The conversation turn stamp has invalid timestamps or identity.", effects: .none)
        }
        return stamp
    }

    private static let operation = "cognition.turn-stamp"
    private static let nextTurn = "The next verified message from the user writes a fresh conversation turn stamp."

    private static func unavailable(_ dataRoot: URL, _ error: any Error) {
        nativeLog("UserTurnStamp unavailable; original bytes preserved: %@", error.localizedDescription)
        RepairOwed.owe(dataRoot, id: "turn-stamp:" + url(dataRoot).path, kind: .run,
            operation: operation, owner: "Conversation turn stamp", words: error.localizedDescription,
            tap: nextTurn)
    }

    public static func record(dataRoot: URL, key: String, door: String? = nil, at date: Date = Date()) {
        let url = url(dataRoot)
        do {
            let keptKey = try CredentialFileLock.withLock(url) {
                let retained = Result { try readSaved(dataRoot) }
                let old = try? retained.get()
                if let old, old.key == key { return old.key }
                if var old, date.timeIntervalSince1970 < old.at {
                    if old.previous.map({ date.timeIntervalSince1970 > $0 }) ?? true {
                        old.previous = date.timeIntervalSince1970
                        try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(old), to: url)
                    }
                    return old.key
                }
                let stamp = Stamp(at: date.timeIntervalSince1970, previous: old?.at, key: key, door: door)
                let bytes = try JSONEncoder().encode(stamp)
                let damaged: Bool
                if case .failure(let error) = retained {
                    unavailable(dataRoot, error)
                    damaged = true
                } else { damaged = false }
                try DurableFiles.writeDataAtomicDurable(bytes, to: url, replacingDamaged: damaged)
                return stamp.key
            }
            RepairOwed.settle(dataRoot, operation: operation, evidence: .init(source: url.path, id: keptKey))
        } catch {
            unavailable(dataRoot, error)
        }
    }

    public static func previous(dataRoot: URL) -> Date? {
        (try? read(dataRoot))?.previous.map { Date(timeIntervalSince1970: $0) }
    }
}
