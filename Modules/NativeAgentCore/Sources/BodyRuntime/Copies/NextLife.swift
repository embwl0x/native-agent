import Darwin
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `NextLife.swift` | The life being made ready beside this one: its folder, the one record that says which copy it is and whether it is whole, and taking it back |

struct NextLife: Codable, Equatable, Sendable {
    static let marker = "next-life.json"

    let id: UUID
    let copy: String
    let at: Date
    let agent: String?
    let arriving: Bool
    let covers: [String]?
    let across: [String]
    var whole = false
    var trouble: String?
    var notes: [String] = []
    var earlier: String?
    var pointLife: String?
    var ancestry: CopyHistory?
    var checkedThrough: Date?
    var checkedBranches: [String: Date]?
    var uncheckedBranches: [String: Date]?
    var carrying: Bool?
    var carriedSelections: Set<String>?
    var stagedBytes: Int64?
    var localBytes: Int64?

    static func folder(beside root: URL) -> URL {
        DataRootLives.next(beside: root)
    }

    static func read(in life: URL) throws -> NextLife? {
        guard try CopyFiles.exists(life) else { return nil }
        try CopyFiles.requireFolder(life)
        guard let bytes = try CopyFiles.smallFile(life.appendingPathComponent(marker), limit: 16 * 1024 * 1024) else { return nil }
        return try JSONDecoder().decode(NextLife.self, from: bytes)
    }

    static func ready(beside root: URL) throws -> NextLife? {
        guard let next = try read(in: folder(beside: root)), next.whole else { return nil }
        return next
    }

    func save(in life: URL) throws {
        try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(self), to: life.appendingPathComponent(Self.marker))
    }

    static func discard(beside root: URL) throws {
        let next = folder(beside: root)
        guard try CopyFiles.exists(next) else { return }
        guard try CopyFiles.isFolder(next), try CopyFiles.exists(next.appendingPathComponent(marker)) || isEmpty(next) else {
            throw CopyFiles.error(409, "\(next.path) holds files I did not put there, so I left it alone. Move it away, then ask me again.")
        }
        let going = next.deletingLastPathComponent().appendingPathComponent(".\(next.lastPathComponent).\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.moveItem(at: next, to: going)
        try FileManager.default.removeItem(at: going)
    }

    private static func isEmpty(_ folder: URL) throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { $0 == ".DS_Store" }
    }

    static func open(_ life: NextLife, beside root: URL) throws -> URL {
        try discard(beside: root)
        let next = folder(beside: root)
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try life.save(in: next)
        return next
    }

    static func exchange(_ next: URL, with root: URL) throws {
        try RootHold.exchanging(next, with: root) {
            guard unsafe renamex_np(next.path, root.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    func holdsCovered(_ path: String) -> Bool {
        covers?.contains { $0 != path && NativeAgentWorkspaceRoot.relativePath($0, under: path) != nil && covering($0) } == true
    }

    func covering(_ path: String) -> Bool {
        CopyLaw.isHeld(path) && (covers.map { CopyLaw.isCovered(path, by: $0) } ?? true) && !across.contains(path)
    }
}
