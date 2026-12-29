import Synchronization
import Foundation
import Darwin
import NativeAgentCore
// Blueprint: | `DataRootLife.swift` | `DataRootLife`, `first`, `life(of:)`; Stamp work at birth; restore stops cross-life work. |

public enum DataRootLife {
    public static let stoppedReason = "restored"
    public static let first = "00000000-0000-0000-0000-000000000000"

    public static func life(of stamp: String?) -> String { stamp ?? first }

    private static let cachedLife = Mutex<[URL: (stamp: SnapshotTailOpLog.FileStamp, id: String)]>([:])

    public static func current(in root: URL) throws -> String {
        let path = root.appendingPathComponent("life-id")
        let key = path.standardizedFileURL
        var info = stat()
        if unsafe lstat(path.path, &info) != 0 {
            guard errno == ENOENT else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let pending = root.appendingPathComponent(".life-\(UUID().uuidString).tmp")
            defer { try? FileManager.default.removeItem(at: pending) }
            try DurableFiles.writeDataAtomicDurable(Data(first.utf8), to: pending)
            if unsafe link(pending.path, path.path) == 0 { try DurableFiles.syncDirectory(root) }
            else if errno != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard unsafe lstat(path.path, &info) == 0 else { throw CocoaError(.fileReadCorruptFile) }
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size == 36 else { throw CocoaError(.fileReadCorruptFile) }
        let stamp = SnapshotTailOpLog.FileStamp(info)
        if let hit = cachedLife.withLock({ $0[key] }), hit.stamp == stamp { return hit.id }
        let id = try String(contentsOf: path, encoding: .utf8)
        guard UUID(uuidString: id)?.uuidString.lowercased() == id else { throw CocoaError(.fileReadCorruptFile) }
        var after = stat()
        if unsafe lstat(path.path, &after) == 0, after.st_mode & S_IFMT == S_IFREG, after.st_size == 36,
           SnapshotTailOpLog.FileStamp(after) == stamp {
            cachedLife.withLock { $0[key] = (stamp, id) }
        }
        return id
    }

    public static func isCurrent(_ lifeID: String?, in root: URL) throws -> Bool {
        try current(in: root) == life(of: lifeID)
    }

    public static func began(in root: URL) throws -> Date {
        _ = try current(in: root)
        var info = stat()
        guard unsafe lstat(root.appendingPathComponent("life-id").path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return Date(timeIntervalSince1970: TimeInterval(info.st_birthtimespec.tv_sec)
            + TimeInterval(info.st_birthtimespec.tv_nsec) / 1_000_000_000)
    }

    public static func begin(in root: URL, id: UUID) throws {
        try DurableFiles.writeDataAtomicDurable(
            Data(id.uuidString.lowercased().utf8), to: root.appendingPathComponent("life-id"))
    }
}
