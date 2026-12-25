import Foundation
import Darwin
import NativeAgentCore
import Synchronization
// Blueprint: | `DurableFiles+FileLock.swift` | `withFileLock`: the file's line in this process, and for a file outside the held root its sidecar too, waited for by the head of the line alone |

final class SidecarWait: Sendable {
    private typealias Waiter = CheckedContinuation<Result<Void, FileLockError>, Never>
    private struct State: ~Copyable {
        var fd: OwnedFD?
        var waiter: Waiter?
        var left = false
    }

    private let path: String
    private let state: Mutex<State>

    init(_ fd: consuming OwnedFD, at path: String) {
        state = Mutex(State(fd: consume fd))
        self.path = path
    }

    func acquire() async throws(FileLockError) -> OwnedFD {
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { start($0) }
        } onCancel: { leave() }
        try result.get()
        let fd = state.withLock { $0.fd.take()! }
        guard !Task.isCancelled else { throw .cancelled }
        return fd
    }

    private func start(_ continuation: Waiter) {
        let leftAlready = state.withLock { state in
            if !state.left { state.waiter = continuation }
            return state.left
        }
        guard !leftAlready else {
            state.withLock { $0.fd = nil }
            continuation.resume(returning: .failure(.cancelled))
            return
        }
        let thread = Thread { [self] in block() }
        thread.name = "file lock wait"
        thread.start()
    }

    private func leave() {
        let waiting = state.withLock { state in
            state.left = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiting?.resume(returning: .failure(.cancelled))
    }

    private func block() {
        let fd = state.withLock { $0.fd?.raw }!
        var locked = flock(fd, LOCK_EX)
        while locked != 0, errno == EINTR { locked = flock(fd, LOCK_EX) }
        let code = errno
        let waiting = state.withLock { state in
            defer { state.waiter = nil }
            if locked != 0 || state.waiter == nil {
                if locked == 0 { _ = flock(fd, LOCK_UN) }
                state.fd = nil
            }
            return state.waiter
        }
        guard let waiting else { return }
        guard locked == 0 else {
            waiting.resume(returning: .failure(.posix(operation: "flock LOCK_EX", path: path, code: code)))
            return
        }
        waiting.resume(returning: .success(()))
    }
}

public extension DurableFiles {
    @concurrent static func withFileLock<T: Sendable>(
        _ targetPath: URL,
        tryingOnce: Bool = false,
        life: TurnDeadline? = nil,
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        let place = try FileQueue.Place(targetPath)
        if let result = try await FileLockScope.withHeldLock(at: place.key, body) { return result }
        let turn: FileQueue.Turn
        if let free = FileQueue.now(place.key) { turn = consume free }
        else if tryingOnce { throw FileLockError.busy(path: place.path) }
        else { turn = try await FileQueue.wait(place.key) }
        guard let sidecar = place.sidecar else {
            return try await FileLockScope.withAcquiredLock(consume turn, sidecar: nil, at: place.key, body)
        }
        let held = try await acquire(sidecar, beside: targetPath, tryingOnce: tryingOnce, life: life)
        return try await FileLockScope.withAcquiredLock(consume turn, sidecar: consume held, at: place.key, body)
    }

    private static func acquire(_ lockPath: String, beside targetPath: URL, tryingOnce: Bool, life: TurnDeadline?) async throws -> OwnedFD {
        let parent = (lockPath as NSString).deletingLastPathComponent
        var attempts = 0
        while true {
            attempts += 1
            let opened: OwnedFD
            do {
                opened = try openSidecar(at: lockPath, flags: O_RDWR)
            } catch FileLockError.posix(_, _, ENOENT) {
                try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                opened = try openSidecar(at: lockPath, flags: O_RDWR)
            }
            let held: OwnedFD
            if try !tryAcquireSidecar(opened.raw, at: lockPath) {
                guard !tryingOnce else { throw FileLockError.busy(path: lockPath) }
                let wait = SidecarWait(consume opened, at: lockPath)
                let watched = life.map { ($0, $0.attach(CredentialFileLock.holderLife(targetPath))) }
                defer { if case let (watch, id)? = watched { watch.detach(id) } }
                do { held = try await wait.acquire() }
                catch FileLockError.cancelled { throw CancellationError() }
            } else { held = consume opened }
            guard try sidecarIsCurrent(held.raw, at: lockPath) else {
                if attempts >= 8 { throw FileLockError.sidecarReplaced(path: lockPath) }
                continue
            }
            markHolder(held.raw)
            return held
        }
    }
}
