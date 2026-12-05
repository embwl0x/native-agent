import Foundation
import SenseCore
import PersistenceCore
// Blueprint: | `BodyDecisionRollups.swift` | File rolling decisions and give settled rollups a new identity |

/// Serializes increments, while the matter's own badge is the only count.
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

    private func file(key: String, title: String, words: String, dataRoot: URL) async throws -> Receipt {
        let forPerson = ForPerson.at(dataRoot)
        let open = try await forPerson.matters().first {
            $0.face?.from == BodyDecidedRow.source && $0.id.hasPrefix(key + ".")
                && (ForPerson.reading($0) == .unread || ForPerson.reading($0) == .read)
        }
        let previous: Int
        if let open {
            guard let badge = open.face?.row?.value, let count = Int(badge), count > 0 else {
                throw JSONRow.Malformed.field("body_decided count")
            }
            previous = count
        } else { previous = 0 }
        let count = previous + 1
        var id = open?.id ?? key + "." + UUID().uuidString.lowercased()
        func matter(_ id: String, _ count: Int) -> Matter {
            Matter(id: id, form: .done, from: BodyDecidedRow.source, title: title,
                summary: "\(count) decision\(count == 1 ? "" : "s")", words: words, badge: String(count))
        }
        if try await forPerson.tell(matter(id, count), doors: []) == .settled {
            id = key + "." + UUID().uuidString.lowercased()
            try await forPerson.tell(matter(id, 1), doors: [])
            return (id, 1)
        }
        return (id, count)
    }
}
