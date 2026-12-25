import Darwin
import Foundation
import Synchronization
// Blueprint: | `FileQueue.swift` | One line per file inside this process, in order of arrival: a waiting task holds no thread, leaves when cancelled, and synchronous callers stand in the same line |

enum FileQueue {
    struct Key: Hashable, Sendable {
        let device: Int32
        let folder: UInt64
        let name: String
    }

    struct Place: Sendable {
        let key: Key
        let path: String

        var sidecar: String? { RootHold.holds(path) ? nil : path + ".lock" }

        init(_ target: URL) throws {
            path = target.path
            let folder = (path as NSString).deletingLastPathComponent
            var info = stat()
            if unsafe stat(folder, &info) != 0 {
                guard errno == ENOENT else { throw FileLockError.posix(operation: "Read the folder of a locked file", path: folder, code: errno) }
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                guard unsafe stat(folder, &info) == 0 else {
                    throw FileLockError.posix(operation: "Read the folder of a locked file", path: folder, code: errno)
                }
            }
            key = Key(device: info.st_dev, folder: info.st_ino, name: (path as NSString).lastPathComponent)
        }
    }

    struct Turn: ~Copyable, Sendable {
        private let key: Key
        fileprivate init(_ key: Key) { self.key = key }
        deinit { FileQueue.pass(key) }
    }

    private struct Waiter: Sendable {
        let id: UUID
        let wake: @Sendable (Bool) -> Void
    }

    private static let lines = Mutex<[Key: [Waiter]]>([:])

    static func now(_ key: Key) -> Turn? {
        let free = lines.withLock { lines in
            guard lines[key] == nil else { return false }
            lines[key] = []
            return true
        }
        guard free else { return nil }
        return Turn(key)
    }

    static func wait(_ key: Key) async throws -> Turn {
        let id = UUID()
        let came = await withTaskCancellationHandler {
            await withCheckedContinuation { (waiting: CheckedContinuation<Bool, Never>) in
                join(key, Waiter(id: id) { waiting.resume(returning: $0) }, cancellable: true)
            }
        } onCancel: { leave(key, id) }
        guard came else { throw CancellationError() }
        let turn = Turn(key)
        try Task.checkCancellation()
        return turn
    }

    static func block(_ key: Key) -> Turn {
        let arrival = DispatchSemaphore(value: 0)
        join(key, Waiter(id: UUID()) { _ in arrival.signal() }, cancellable: false)
        arrival.wait()
        return Turn(key)
    }

    private static func join(_ key: Key, _ waiter: Waiter, cancellable: Bool) {
        let settled = lines.withLock { lines -> Bool? in
            guard lines[key] != nil else {
                lines[key] = []
                return true
            }
            if cancellable, Task.isCancelled { return false }
            lines[key]?.append(waiter)
            return nil
        }
        if let settled { waiter.wake(settled) }
    }

    private static func leave(_ key: Key, _ id: UUID) {
        let left = lines.withLock { lines -> Waiter? in
            guard let place = lines[key]?.firstIndex(where: { $0.id == id }) else { return nil }
            return lines[key]?.remove(at: place)
        }
        left?.wake(false)
    }

    private static func pass(_ key: Key) {
        let next = lines.withLock { lines -> Waiter? in
            guard lines[key]?.isEmpty == false else {
                lines[key] = nil
                return nil
            }
            return lines[key]?.removeFirst()
        }
        next?.wake(true)
    }
}
