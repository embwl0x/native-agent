import Darwin
import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `RootHold.swift` | The one lock on a data root: a body takes the folder at launch and holds it until the process ends, so nothing inside it needs a lock of its own; a body that is quitting shares the lock, so the next one can tell it from a body that stays; a life exchanged for another is held before the exchange |

public enum RootHold {
    public enum Holder: Sendable { case none, leaving, staying }

    private final class Grip: Sendable {
        private let folder: OwnedFD
        init(_ folder: consuming OwnedFD) { self.folder = consume folder }
        func share() { _ = flock(folder.raw, LOCK_SH | LOCK_NB) }
    }

    private static let grips = Mutex<[String: Grip]>([:])

    public static func take(_ root: URL) throws -> Bool {
        while true {
            if holds(root.path + "/") { return true }
            let folder = try open(root.path)
            guard try tryAcquireSidecar(folder.raw, at: root.path) else { return false }
            if try keep(consume folder, at: root.path) { return true }
        }
    }

    @concurrent public static func wait(_ root: URL) async throws {
        while true {
            let folder = try await SidecarWait(open(root.path), at: root.path).acquire()
            if try keep(consume folder, at: root.path) { return }
        }
    }

    public static func holder(of root: URL) throws -> Holder {
        let folder = try open(root.path)
        guard flock(folder.raw, LOCK_SH | LOCK_NB) == 0 else {
            guard errno == EWOULDBLOCK else { throw FileLockError.posix(operation: "flock LOCK_SH", path: root.path, code: errno) }
            return .staying
        }
        return try tryAcquireSidecar(folder.raw, at: root.path) ? .none : .leaving
    }

    public static func leave() {
        grips.withLock { $0.values.forEach { $0.share() } }
    }

    private static func open(_ path: String) throws(FileLockError) -> OwnedFD {
        guard let folder = OwnedFD(raw: unsafe Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)) else {
            throw .posix(operation: "Open the data root", path: path, code: errno)
        }
        return folder
    }

    private static func keep(_ folder: consuming OwnedFD, at path: String) throws(FileLockError) -> Bool {
        var held = stat(), standing = stat()
        guard unsafe fstat(folder.raw, &held) == 0, unsafe stat(path, &standing) == 0 else {
            throw .posix(operation: "Read the data root", path: path, code: errno)
        }
        guard held.st_dev == standing.st_dev, held.st_ino == standing.st_ino else { return false }
        let grip = Grip(consume folder)
        grips.withLock { $0[path] = grip }
        return true
    }

    package static func exchanging(_ next: URL, with root: URL, _ exchange: () throws -> Void) throws {
        guard try take(next) else { throw FileLockError.busy(path: next.path) }
        let taken = grips.withLock { $0.removeValue(forKey: next.path) }
        try exchange()
        grips.withLock { if $0[root.path] != nil { $0[root.path] = taken } }
    }

    static func holds(_ path: String) -> Bool {
        grips.withLock { grips in
            grips.keys.contains { root in
                path.utf8.starts(with: root.utf8) && path.utf8.dropFirst(root.utf8.count).first == UInt8(ascii: "/")
            }
        }
    }
}
