import Foundation
import Darwin
import NativeAgentCore
import Synchronization
// Blueprint: | `SwiftNativePersistenceCore+FileLock.swift` | Acquire and release asynchronous sidecar locks with cancellation |

/// One wait for a busy sidecar: a thread of its own blocks in `flock` while the caller awaits. Whichever side leaves first decides who
/// releases: a caller resumed with the lock owns the descriptor; a caller that left (Stop) hands it to the thread, which releases the lock
/// the moment it gets it.
private final class SidecarWait: Sendable {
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
        return state.withLock { $0.fd.take()! }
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

public extension SwiftNativePersistenceCore {
    /// Hold the target's sidecar lock for `body`; release completes with the body. A busy lock is waited for in a blocking `flock` on a
    /// thread of its own, never the cooperative pool: the kernel releases a dead holder's lock, so the wait lasts only while its holder
    /// lives, and the caller's Stop ends it at once. `life`, the watch of the call waiting, is shown the holder while it waits.
    /// - Parameter tryingOnce: take the lock only if it is free; busy throws `ETIMEDOUT` in the `FileLock` domain.
    @concurrent static func withFileLock<T: Sendable>(
        _ targetPath: URL,
        tryingOnce: Bool = false,
        life: TurnDeadline? = nil,
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        let lockPath = targetPath.path + ".lock"
        if FileLockScope.heldLockPaths.contains(lockPath) {
            return try await body()
        }
        let parent = (lockPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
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
            let fd = held.raw
            defer { _ = flock(fd, LOCK_UN) }
            guard try sidecarIsCurrent(fd, at: lockPath) else {
                if attempts >= 8 {
                    throw FileLockError.sidecarReplaced(path: lockPath)
                }
                continue
            }
            markHolder(fd)
            return try await FileLockScope.$heldLockPaths.withValue(FileLockScope.heldLockPaths.union([lockPath])) {
                try await body()
            }
        }
    }
}
