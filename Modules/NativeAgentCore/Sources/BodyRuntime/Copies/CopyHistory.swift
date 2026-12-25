import Foundation
import PersistenceCore
// Blueprint: | `CopyHistory.swift` | A history follows the agent across moves, a branch names one running life and the parent names the last snapshot it continued from |

struct CopyHistory: Codable, Equatable, Sendable {
    static let filename = "copy-history.json"
    let history: UUID
    var branch: UUID
    var parent: UUID?

    static func identity(_ raw: String?) -> UUID? {
        guard let raw, let id = UUID(uuidString: raw), id.uuidString != DataRootLife.first else { return nil }
        return id
    }

    static func lifeID(in root: URL) throws -> String? {
        guard let bytes = try CopyFiles.smallFile(root.appendingPathComponent("life-id"), limit: 36) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func origin(life: UUID?, snapshot: UUID?) -> Self? {
        (life ?? snapshot).map { Self(history: $0, branch: $0) }
    }

    static func read(in root: URL) throws -> Self? {
        guard let bytes = try CopyFiles.smallFile(root.appendingPathComponent(filename), limit: 4096) else {
            return try origin(life: identity(lifeID(in: root)), snapshot: nil)
        }
        let value = try JSONDecoder().decode(Self.self, from: bytes)
        guard value.history.uuidString != DataRootLife.first, value.branch.uuidString != DataRootLife.first else {
            throw CopyFiles.error(422, "I can't tell which history this copy belongs to.")
        }
        return value
    }

    static func start(in root: URL) throws -> Self {
        if let present = try read(in: root) { return present }
        let first = Self(history: UUID(), branch: UUID())
        try first.save(in: root)
        return first
    }

    func save(in root: URL) throws {
        try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(self), to: root.appendingPathComponent(Self.filename))
    }

    func following(_ snapshot: UUID) -> Self {
        Self(history: history, branch: branch, parent: snapshot)
    }
}
