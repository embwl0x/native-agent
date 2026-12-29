import Darwin
import Foundation
import GRDB
import PersistenceCore
import Synchronization
// Blueprint: | `RowStore.swift` | `RowStore`: one SQLite file of an owner's rows, held open once for its place and used by its reads, writes and repair alike, its path checked for links each time; the earlier file its rows came from is made into a whole store beside the place, closed and renamed in without replacing anything, and then leaves, and earlier places that hold them as many files are taken over the same way and stay as they are; so a file in its place without its table is damage, refused with its bytes kept |

package final class RowStore: Sendable {
    package struct Shape: Sendable {
        fileprivate enum Earlier: Sendable {
            case file(String, @Sendable (Data, Database) throws -> Void)
            case places(@Sendable (Database) throws -> Void)
        }

        let table: String
        let schema: String
        fileprivate let earlier: Earlier

        package init(table: String, schema: String, earlier: String, takeOver: @escaping @Sendable (Data, Database) throws -> Void) {
            self.table = table
            self.schema = schema
            self.earlier = .file(earlier, takeOver)
        }

        package init(table: String, schema: String, takeOver: @escaping @Sendable (Database) throws -> Void) {
            self.table = table
            self.schema = schema
            self.earlier = .places(takeOver)
        }
    }

    package struct Refused: LocalizedError {
        let words: String
        package var errorDescription: String? { words }
    }

    private struct Held {
        let queue: DatabaseQueue
        let device: dev_t
        let inode: ino_t
    }

    private static let stores = Mutex<[String: RowStore]>([:])

    private let file: URL
    private let shape: Shape
    private let held = Mutex<Held?>(nil)

    package static func at(_ file: URL, _ shape: Shape) -> RowStore {
        stores.withLock { stores in
            if let known = stores[file.path] { return known }
            let store = RowStore(file, shape)
            stores[file.path] = store
            return store
        }
    }

    private init(_ file: URL, _ shape: Shape) {
        self.file = file
        self.shape = shape
    }

    private var earlier: URL? {
        guard case .file(let name, _) = shape.earlier else { return nil }
        return file.deletingLastPathComponent().appendingPathComponent(name)
    }

    private func filling() throws -> ((Database) throws -> Void)? {
        switch shape.earlier {
        case .places(let takeOver): return takeOver
        case .file(_, let takeOver):
            guard let earlier, try Self.metadata(earlier) != nil else { return nil }
            let bytes = try Self.bytes(of: earlier)
            return { try takeOver(bytes, $0) }
        }
    }

    package func stands() throws -> Bool {
        try held.withLock { _ in try placed(makingNew: false) != nil }
    }

    package func read<Value>(_ body: (Database) throws -> Value) throws -> Value? {
        try queue(makingNew: false)?.read(body)
    }

    package func write<Value>(_ body: (Database) throws -> Value) throws -> Value {
        guard let queue = try queue(makingNew: true) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: file.path]) }
        return try queue.write(body)
    }

    private func queue(makingNew: Bool) throws -> DatabaseQueue? {
        try held.withLock { held in
            guard let info = try placed(makingNew: makingNew) else {
                held = nil
                return nil
            }
            if let known = held, known.device == info.st_dev, known.inode == info.st_ino { return known.queue }
            held = nil
            let queue = try DatabaseQueue(path: file.path, configuration: Self.configuration)
            guard try queue.read({ try $0.tableExists(shape.table) }) else {
                throw Refused(words: "\(file.path) holds no \(shape.table) rows and no place for them, so it is damaged. Its bytes were kept.")
            }
            if let earlier, try Self.metadata(earlier) != nil { try FileManager.default.removeItem(at: earlier) }
            held = Held(queue: queue, device: info.st_dev, inode: info.st_ino)
            return queue
        }
    }

    private func placed(makingNew: Bool) throws -> stat? {
        if let info = try Self.metadata(file) { return info }
        let fill = try filling()
        guard makingNew || fill != nil else { return nil }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let making = folder.appendingPathComponent("." + file.lastPathComponent + ".new")
        for left in [making.path, making.path + "-journal"] {
            if unsafe unlink(left) != 0, errno != ENOENT { throw Self.failure(errno, left) }
        }
        guard FileManager.default.createFile(atPath: making.path, contents: nil, attributes: [.posixPermissions: NSNumber(value: Int16(0o600))]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: making.path])
        }
        let queue = try DatabaseQueue(path: making.path, configuration: Self.configuration)
        try queue.write { db in
            try db.execute(sql: shape.schema)
            try fill?(db)
        }
        try queue.close()
        if unsafe renamex_np(making.path, file.path, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            _ = unsafe unlink(making.path)
            guard code == EEXIST else { throw Self.failure(code, file.path) }
        }
        try DurableFiles.syncDirectory(folder)
        return try Self.metadata(file)
    }

    private static var configuration: Configuration {
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        configuration.prepareDatabase { try $0.execute(sql: "PRAGMA fullfsync = ON") }
        return configuration
    }

    private static func metadata(_ url: URL) throws -> stat? {
        do {
            guard let info = try VerifiedPath.entryMetadata(url) else { return nil }
            guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                throw Refused(words: "\(url.path) is a link or no plain file. Nothing was read or written through it.")
            }
            return info
        } catch let failure as VerifiedPath.Failure { throw Refused(words: "\(url.path): \(failure.message)") }
    }

    private static func bytes(of url: URL) throws -> Data {
        do {
            let source = FileHandle(fileDescriptor: try VerifiedPath.open(url, flags: O_RDONLY | O_NONBLOCK), closeOnDealloc: true)
            return try source.readToEnd() ?? Data()
        } catch let failure as VerifiedPath.Failure { throw Refused(words: "\(url.path): \(failure.message)") }
    }

    private static func failure(_ code: Int32, _ path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
    }
}
