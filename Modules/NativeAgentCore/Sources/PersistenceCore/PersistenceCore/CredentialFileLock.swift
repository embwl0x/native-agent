import CryptoKit
import Foundation
import Darwin
import NativeAgentCore
// Blueprint: | `CredentialFileLock.swift` | Own synchronous credential locking and shared sidecar acquisition |

func openSidecar(at path: String, flags: Int32) throws(FileLockError) -> OwnedFD {
    guard let fd = OwnedFD(raw: unsafe Darwin.open(path, flags | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)) else { throw .posix(operation: "Open lock", path: path, code: errno) }
    return fd
}

func tryAcquireSidecar(_ fd: Int32, at path: String) throws(FileLockError) -> Bool {
    if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
    let code = errno
    guard code == EWOULDBLOCK else { throw .posix(operation: "flock LOCK_EX", path: path, code: code) }
    return false
}

func sidecarIsCurrent(_ fd: Int32, at path: String) throws(FileLockError) -> Bool {
    var held = stat()
    var atPath = stat()
    guard unsafe fstat(fd, &held) == 0, unsafe lstat(path, &atPath) == 0 else {
        throw .posix(operation: "Read lock identity", path: path, code: errno)
    }
    guard (held.st_mode & S_IFMT) == S_IFREG else { throw .notRegularFile(path: path) }
    return held.st_dev == atPath.st_dev && held.st_ino == atPath.st_ino
}

/// The holder names itself in the sidecar, so a waiter can ask whether the process holding the lock still runs. A sidecar that already
/// names this process is left untouched: taking a lock, reads included, writes to disk only when the holder changes.
func markHolder(_ fd: Int32) {
    let pid = Array("\(getpid())\n".utf8)
    var named = [UInt8](repeating: 0, count: pid.count + 1)
    let read = unsafe named.withUnsafeMutableBytes { unsafe pread(fd, $0.baseAddress, $0.count, 0) }
    if read == pid.count, named.prefix(pid.count).elementsEqual(pid) { return }
    if ftruncate(fd, 0) == 0 { _ = unsafe pid.withUnsafeBytes { unsafe pwrite(fd, $0.baseAddress, $0.count, 0) } }
}

/// Serialize synchronous file transactions on the same sidecar as async acquisition.
public enum CredentialFileLock {
    /// What a call waiting for this lock waits on: the process holding it, as the holder named itself in the sidecar. Alive while that other
    /// process runs; held in this process, or by a holder that named nothing, it cannot say.
    public static func holderLife(_ targetPath: URL) -> CallLife {
        let lockPath = targetPath.path + ".lock"
        return CallLife(what: "the process holding the lock on \(targetPath.lastPathComponent)") {
            guard let named = try? String(contentsOfFile: lockPath, encoding: .utf8),
                  let pid = pid_t(named.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0, pid != getpid() else { return .unknown }
            return kill(pid, 0) == 0 || errno == EPERM ? .alive : .unknown
        }
    }

    /// One attempt; contention defers the transaction, while unreadable or replaced lock identity throws.
    public static func tryWithLock<T>(_ targetPath: URL, _ body: () throws -> T) throws -> T? {
        let lockPath = targetPath.path + ".lock"
        if FileLockScope.heldLockPaths.contains(lockPath) { return try body() }
        try FileManager.default.createDirectory(
            atPath: (lockPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        let descriptor = try openSidecar(at: lockPath, flags: O_RDWR)
        let fd = descriptor.raw
        guard try tryAcquireSidecar(fd, at: lockPath) else { return nil }
        defer { _ = flock(fd, LOCK_UN) }
        guard try sidecarIsCurrent(fd, at: lockPath) else {
            throw FileLockError.sidecarReplaced(path: lockPath)
        }
        markHolder(fd)
        return try FileLockScope.$heldLockPaths.withValue(FileLockScope.heldLockPaths.union([lockPath])) {
            try body()
        }
    }

    /// `life` is the watch of the call waiting for the lock: while it waits, the holder is what it waits on.
    public static func withLock<T>(_ targetPath: URL, life: TurnDeadline? = nil, _ body: () throws -> T) throws -> T {
        let lockPath = targetPath.path + ".lock"
        if FileLockScope.heldLockPaths.contains(lockPath) {
            return try body()
        }
        let parent = (lockPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        let descriptor = try openSidecar(at: lockPath, flags: O_RDWR)
        let fd = descriptor.raw
        let watched = life.map { ($0, $0.attach(holderLife(targetPath))) }
        let locked = flock(fd, LOCK_EX)
        let code = errno
        if case let (watch, id)? = watched { watch.detach(id) }
        guard locked == 0 else {
            throw FileLockError.posix(operation: "flock LOCK_EX", path: lockPath, code: code)
        }
        defer { _ = flock(fd, LOCK_UN) }
        guard try sidecarIsCurrent(fd, at: lockPath) else {
            throw FileLockError.sidecarReplaced(path: lockPath)
        }
        guard fchmod(fd, 0o600) == 0 else {
            throw FileLockError.posix(operation: "Secure lock permissions", path: lockPath, code: errno)
        }
        markHolder(fd)
        return try FileLockScope.$heldLockPaths.withValue(FileLockScope.heldLockPaths.union([lockPath])) {
            try body()
        }
    }

    /// Credential generation hashes only token and account-identity fields, excluding provider settings.
    public static func credentialGeneration(ofFileContents data: Data?) -> String {
        guard let data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return "absent" }
        let nested = (obj["tokens"] as? [String: Any]) ?? [:]
        let fields = ["access_token", "refresh_token", "id_token", "account_id",
                      "oauth_account_identity", "refresh_token_account_identity"]
            .map { key -> String in
                let value = (obj[key] as? String) ?? (nested[key] as? String) ?? ""
                return "\(key)=\(value)"
            }
            .joined(separator: "\n")
        return SHA256.hash(data: Data(fields.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
