import Foundation
import SenseCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `BodyDecisionRollups.swift` | File rolling decisions on one row per key, folding every active record of the key into it, and give settled rollups a new identity |

actor BodyDecisionRollups {
    static let shared = BodyDecisionRollups()
    private typealias Receipt = (id: String, decisions: Int)
    private var pending: [String: (token: UUID, work: Task<Result<Receipt, Error>, Never>)] = [:]

    func tell(key: String, title: String, words: String, dataRoot: URL) async throws -> (id: String, decisions: Int) {
        let scope = dataRoot.standardizedFileURL.path + "#" + key
        let previous = pending[scope]?.work
        let token = UUID()
        let work = Task { () -> Result<Receipt, Error> in
            _ = await previous?.value
            do { return .success(try await self.file(key: key, title: title, words: words, dataRoot: dataRoot)) }
            catch { return .failure(error) }
        }
        pending[scope] = (token, work)
        let result = await work.value
        if pending[scope]?.token == token { pending[scope] = nil }
        return try result.get()
    }

    static func count(_ matter: Experience) -> Int {
        Int(matter.face?.row?.value ?? "") ?? 1
    }

    private func file(key: String, title: String, words: String, dataRoot: URL) async throws -> Receipt {
        let forPerson = ForPerson.at(dataRoot)
        let active = try await forPerson.matters().filter {
            $0.face?.from == BodyDecidedRow.source && $0.id.hasPrefix(key + ".") && !$0.id.dropFirst(key.count + 1).contains(".")
                && (ForPerson.reading($0) == .unread || ForPerson.reading($0) == .read)
        }
        var recorded: [String: Int] = [:]
        for matter in active {
            guard let badge = matter.face?.row?.value, let count = Int(badge), count > 0 else {
                throw JSONRow.Malformed.field("body_decided count")
            }
            recorded[matter.id] = count
        }
        var id = active.first?.id ?? key + "." + UUID().uuidString.lowercased()
        var count = recorded.values.reduce(0, +) + 1
        func matter(_ id: String, _ count: Int) -> Matter {
            Matter(id: id, form: .done, from: BodyDecidedRow.source, title: title,
                summary: "\(count) decision\(count == 1 ? "" : "s")", words: words, badge: String(count))
        }
        if try await forPerson.tell(matter(id, count), doors: []) == .settled {
            count -= recorded[id] ?? 0
            id = key + "." + UUID().uuidString.lowercased()
            try await forPerson.tell(matter(id, count), doors: [])
        }
        for other in active where other.id != id { try await forPerson.putAway(other.id, .resolved) }
        return (id, count)
    }
}
