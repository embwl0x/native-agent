import CryptoKit
import Foundation
import Darwin
import Synchronization
import NativeAgentShared
// Blueprint: | `DurableFiles.swift` | Read and write checked JSON and settle durable byte writes |

extension CocoaError {
    public var isFileAbsent: Bool { code == .fileNoSuchFile || code == .fileReadNoSuchFile }
}

public enum DurableFiles {

    package static func openRegularFeed(_ path: URL) throws -> FileHandle {
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            if code == ENOENT { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: path.path]) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path.path])
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard unsafe fstat(fd, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path.path])
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw PersistenceCoreError.ioFailure("The feed at \(path.path) is not a regular file.")
        }
        return handle
    }

    @concurrent public static func readJSON(_ path: URL, ifMissing: JSONValue) async throws -> JSONValue {
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch CocoaError.fileReadNoSuchFile {
            return ifMissing
        } catch {
            nativeLog("readJSON: %@ could not be read: %@", path.path, error.localizedDescription)
            throw PersistenceCoreError.ioFailure("read \(path.path) failed: \(error.localizedDescription)")
        }
        do {
            return try JSONValue.parse(data)
        } catch {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            var copy = path.deletingLastPathComponent()
                .appendingPathComponent("\(path.lastPathComponent).corrupt-\(digest.prefix(12))")
            var quarantine: String?
            if Self.isPrivateQuarantine(copy, matching: data) {
                quarantine = copy.path
            } else {
                var info = stat()
                if unsafe lstat(copy.path, &info) == 0 || errno != ENOENT {
                    copy = copy.appendingPathExtension(UUID().uuidString.lowercased())
                }
                do {
                    try Self.writeDataAtomicDurable(data, to: copy)
                    quarantine = copy.path
                } catch { quarantine = nil }
            }
            nativeLog("readJSON: %@ is not valid JSON (%d bytes); bytes kept at %@",
                  path.path, data.count, quarantine ?? "nowhere (quarantine write failed)")
            throw PersistenceCoreError.corruptJSON(path: path.path, quarantine: quarantine)
        }
    }

    private static func isPrivateQuarantine(_ path: URL, matching data: Data) -> Bool {
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { _ = close(fd) }
        var info = stat()
        guard unsafe fstat(fd, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o7777 == 0o600,
              info.st_uid == geteuid(),
              info.st_size == data.count else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        return (try? handle.readToEnd()) == data
    }

    @concurrent public static func writeJSON(_ value: JSONValue, to path: URL) async throws {
        let dir = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload = try value.serializedData(pretty: true)
        try Self.atomicWrite(payload, to: path)
    }

    @concurrent public static func writeDataAtomicDurableAsync(_ data: Data, to path: URL) async throws {
        try Self.writeDataAtomicDurable(data, to: path)
    }

    public static func writeDataAtomicDurable(_ data: Data, to path: URL) throws {
        _ = try writeDataAtomicDurable(data, to: path, trackingRevision: false)
    }

    package static func writeDataAtomicDurable(_ data: Data, to path: URL, replacingDamaged: Bool) throws {
        guard replacingDamaged else {
            try writeDataAtomicDurable(data, to: path)
            return
        }
        _ = try preserveDamagedFile(at: path)
        try atomicWrite(data, to: path, fullFlush: true, cloningExisting: false)
    }

    package static func preserveDamagedFile(at path: URL, beside original: URL? = nil) throws -> URL {
        let source = try openRegularFeed(path)
        let bytes = try source.readToEnd() ?? Data()
        let original = original ?? path
        let directory = original.deletingLastPathComponent()
        let staging = directory.appendingPathComponent(".\(UUID().uuidString.lowercased()).damaged")
        defer { _ = unlink(staging.path) }
        try atomicWrite(bytes, to: staging, fullFlush: true, cloningExisting: false)
        var timestamp = Int64(Date().timeIntervalSince1970)
        while true {
            let archive = directory.appendingPathComponent("\(original.lastPathComponent).damaged-\(timestamp)")
            if renamex_np(staging.path, archive.path, UInt32(RENAME_EXCL)) == 0 {
                try syncDirectory(directory)
                return archive
            }
            let code = errno
            guard code == EEXIST else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: archive.path])
            }
            timestamp += 1
        }
    }

    package static func writeDataAtomicDurable(_ data: Data, to path: URL,
                                               trackingRevision: Bool, privateFile: Bool = false) throws -> SnapshotTailOpLog.FileStamp? {
        let dir = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try atomicWrite(data, to: path, fullFlush: true, trackingRevision: trackingRevision, privateFile: privateFile)
    }

    public static func appendLines(_ data: Data, to path: URL) throws {
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try appendBytes(data, to: path)
    }

    public static func appendOwnedBytes(_ data: Data, to path: URL, durable: Bool = false) throws {
        try appendBytes(data, to: path, durable: durable)
    }

    @discardableResult
    static func appendBytes(
        _ data: Data,
        to path: URL,
        durable: Bool = false,
        privateFile: Bool = false,
        trackingRevision: Bool = false
    ) throws -> AppendRevision? {
        if !JSONLPathOwnedAppendPermit.isInsideCappedAppend,
           jsonlPathOwnedCapPolicy(for: path) != nil {
            throw JSONLPathOwnedAppendError.rawAppendToPathOwnedFeed(
                path.standardizedFileURL.path
            )
        }
        let directory = path.deletingLastPathComponent()
        let parentFD = durable ? open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC) : AT_FDCWD
        if durable && parentFD < 0 {
            throw PersistenceCoreError.ioFailure("Cannot open append directory at \(directory.path): \(unsafe String(cString: strerror(errno)))")
        }
        defer { if durable { _ = close(parentFD) } }
        let fd = openat(parentFD, durable ? path.lastPathComponent : path.path, O_RDWR | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw PersistenceCoreError.ioFailure("open(append) failed: \(unsafe String(cString: strerror(errno)))")
        }
        var handedOff = false
        defer { if !handedOff { _ = Darwin.close(fd) } }
        var info = stat()
        guard unsafe fstat(fd, &info) == 0 else {
            throw PersistenceCoreError.ioFailure("Cannot inspect append framing at \(path.path): \(unsafe String(cString: strerror(errno)))")
        }
        var payload = data
        if info.st_size > 0 {
            var lastByte: UInt8 = 0
            var count: Int
            repeat { count = unsafe pread(fd, &lastByte, 1, info.st_size - 1) } while count < 0 && errno == EINTR
            guard count == 1 else {
                throw PersistenceCoreError.ioFailure("Cannot read append framing at \(path.path): \(count == 0 ? "file shortened" : unsafe String(cString: strerror(errno)))")
            }
            if lastByte != 10 { payload = Data([10]) + data }
        }
        try unsafe payload.withUnsafeBytes { raw in
            guard var ptr = unsafe raw.baseAddress else { return }
            var remaining = raw.count
            while remaining > 0 {
                let n = unsafe write(fd, ptr, remaining)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw PersistenceCoreError.ioFailure("write failed: \(unsafe String(cString: strerror(errno)))")
                }
                guard n > 0 else { throw PersistenceCoreError.ioFailure("append made no progress") }
                unsafe ptr = ptr.advanced(by: n)
                remaining -= n
            }
        }
        if privateFile { _ = fchmod(fd, 0o600) }
        var after = stat()
        let revision = trackingRevision && (unsafe fstat(fd, &after)) == 0 && after.st_size == info.st_size + off_t(payload.count)
            ? AppendRevision(before: .init(info), after: .init(after)) : nil
        handedOff = true
        try flushAndClose(fd: fd, path: path, durable: durable)
        if durable {
            try syncAppendDirectory(parentFD, path: path, file: info)
        }
        return revision
    }

    private struct SyncedAppendEntry: Equatable {
        let device: dev_t
        let inode: ino_t
        let directory: SnapshotTailOpLog.FileStamp
    }

    private static let syncedEntries = Mutex<[String: SyncedAppendEntry]>([:])

    private static func syncAppendDirectory(_ fd: Int32, path: URL, file: stat) throws {
        var directory = stat()
        guard unsafe fstat(fd, &directory) == 0 else {
            throw PersistenceCoreError.ioFailure("Cannot inspect directory for \(path.path): \(unsafe String(cString: strerror(errno)))")
        }
        let entry = SyncedAppendEntry(device: file.st_dev, inode: file.st_ino, directory: .init(directory))
        let key = path.standardizedFileURL.path
        if syncedEntries.withLock({ $0[key] == entry }) { return }
        try syncDescriptor(fd: fd, path: path.deletingLastPathComponent(), driveCache: false)
        syncedEntries.withLock { $0[key] = entry }
    }

    static func flushAndClose(
        fd: Int32,
        path: URL,
        durable: Bool
    ) throws {
        var flushError: PersistenceCoreError?
        if durable {
            do {
                try syncDescriptor(fd: fd, path: path, driveCache: true)
            } catch let error as PersistenceCoreError {
                flushError = error
            }
        }
        let closeErrno = Darwin.close(fd) == -1 ? errno : 0
        if let flushError { throw flushError }
        if closeErrno != 0 && closeErrno != EINTR {
            let message = "close(append \(path.lastPathComponent)) failed: \(unsafe String(cString: strerror(closeErrno)))"
            if durable { throw PersistenceCoreError.ioFailure(message) }
            FileHandle.standardError.write(Data("PersistenceCore: \(message)\n".utf8))
        }
    }

    private static func syncDescriptor(fd: Int32, path: URL, driveCache: Bool) throws {
        var code: Int32 = 0
        for _ in 0..<8 {
            let result = driveCache ? Darwin.fcntl(fd, F_FULLFSYNC) : Darwin.fsync(fd)
            code = result == -1 ? errno : 0
            if code == 0 { return }
            if code != EINTR { break }
        }
        let operation = driveCache ? "F_FULLFSYNC" : "fsync"
        throw PersistenceCoreError.ioFailure(
            "\(operation)(\(path.lastPathComponent)) failed: \(unsafe String(cString: strerror(code))) — durability unproven"
        )
    }

    @discardableResult
    package static func atomicWrite(_ data: Data, to path: URL, fullFlush: Bool = false,
                                    trackingRevision: Bool = false, privateFile: Bool = false,
                                    cloningExisting: Bool = true) throws -> SnapshotTailOpLog.FileStamp? {
        let dir = path.deletingLastPathComponent()
        let name = path.lastPathComponent
        let directoryFD = open(dir.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directoryFD >= 0 else {
            throw PersistenceCoreError.ioFailure("open(parent directory) failed: \(unsafe String(cString: strerror(errno)))")
        }
        defer { _ = close(directoryFD) }
        let tmpName = ".\(UUID().uuidString.lowercased()).tmp"
        let tmpPath = dir.appendingPathComponent(tmpName)

        var existing = stat()
        let cloned = cloningExisting && !privateFile && (unsafe fstatat(directoryFD, name, &existing, AT_SYMLINK_NOFOLLOW)) == 0
            && (existing.st_mode & S_IFMT) == S_IFREG
            && (existing.st_mode & (0o7777 & ~0o600)) == 0
            && existing.st_uid == geteuid()
            && clonefileat(directoryFD, name, directoryFD, tmpName, UInt32(CLONE_NOFOLLOW)) == 0
        let fd = cloned
            ? openat(directoryFD, tmpName, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            : openat(directoryFD, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd < 0 {
            let err = unsafe String(cString: strerror(errno))
            if cloned { _ = unlinkat(directoryFD, tmpName, 0) }
            throw PersistenceCoreError.ioFailure("open(tmp) failed: \(err)")
        }
        var fdClosed = false
        var didRename = false
        defer {
            if !fdClosed {
                if close(fd) != 0 {
                    let err = unsafe String(cString: strerror(errno))
                    FileHandle.standardError.write(Data("PersistenceCore: close(tmp fd) failed: \(err)\n".utf8))
                }
            }
            if !didRename {
                _ = unlinkat(directoryFD, tmpName, 0)
            }
        }
        var base = stat()
        guard unsafe fstat(fd, &base) == 0 else {
            throw PersistenceCoreError.ioFailure("fstat(tmp) failed: \(unsafe String(cString: strerror(errno)))")
        }
        let mode = base.st_mode & 0o7777
        guard (base.st_mode & S_IFMT) == S_IFREG, base.st_uid == geteuid(), (mode & ~0o600) == 0 else {
            throw PersistenceCoreError.ioFailure("Temporary replacement for \(name) is not a private regular file.")
        }
        if mode != 0o600 {
            guard fchmod(fd, 0o600) == 0 else {
                throw PersistenceCoreError.ioFailure("fchmod(tmp) failed: \(unsafe String(cString: strerror(errno)))")
            }
        }
        if privateFile {
            if let acl = unsafe acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
                _ = unsafe acl_free(UnsafeMutableRawPointer(acl))
                throw PersistenceCoreError.ioFailure("Temporary replacement for \(name) has an access control list.")
            }
            guard errno == ENOENT else {
                throw PersistenceCoreError.ioFailure("Cannot inspect ACL for \(name): \(unsafe String(cString: strerror(errno)))")
            }
        }
        let baseSize = cloned ? Int(base.st_size) : 0
        var kept = 0
        let comparable = min(baseSize, data.count)
        if comparable > 0 {
            var chunk = [UInt8](repeating: 0, count: 1 << 20)
            try unsafe data.withUnsafeBytes { raw in
                while kept < comparable {
                    let want = min(chunk.count, comparable - kept)
                    let got = unsafe chunk.withUnsafeMutableBytes { unsafe pread(fd, $0.baseAddress, want, off_t(kept)) }
                    if got < 0 {
                        if errno == EINTR { continue }
                        throw PersistenceCoreError.ioFailure("read(tmp) failed: \(unsafe String(cString: strerror(errno)))")
                    }
                    guard got > 0 else { return }
                    let same = unsafe chunk.withUnsafeBytes { unsafe memcmp($0.baseAddress!, raw.baseAddress!.advanced(by: kept), got) } == 0
                    if same { kept += got; continue }
                    var index = 0
                    while index < got, chunk[index] == raw[kept + index] { index += 1 }
                    kept += index
                    return
                }
            }
        }
        try unsafe data.withUnsafeBytes { raw in
            guard raw.count > kept else { return }
            var ptr = unsafe raw.baseAddress!.advanced(by: kept)
            var offset = off_t(kept)
            var remaining = raw.count - kept
            while remaining > 0 {
                let n = unsafe pwrite(fd, ptr, remaining, offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    let err = unsafe String(cString: strerror(errno))
                    throw PersistenceCoreError.ioFailure("write(tmp) failed: \(err)")
                }
                guard n > 0 else { throw PersistenceCoreError.ioFailure("write(tmp) made no progress") }
                unsafe ptr = ptr.advanced(by: n)
                offset += off_t(n)
                remaining -= n
            }
        }
        if baseSize != data.count, cloned, ftruncate(fd, off_t(data.count)) != 0 {
            throw PersistenceCoreError.ioFailure("truncate(tmp) failed: \(unsafe String(cString: strerror(errno)))")
        }
        if fullFlush {
            try syncDescriptor(fd: fd, path: tmpPath, driveCache: true)
        } else if fsync(fd) != 0 {
            let err = unsafe String(cString: strerror(errno))
            throw PersistenceCoreError.ioFailure("fsync(tmp) failed: \(err)")
        }
        var original = stat()
        if trackingRevision && (unsafe fstat(fd, &original)) != 0 {
            throw PersistenceCoreError.ioFailure("Cannot identify replacement for \(path.path): \(unsafe String(cString: strerror(errno)))")
        }
        if close(fd) != 0 {
            fdClosed = true
            let err = unsafe String(cString: strerror(errno))
            throw PersistenceCoreError.ioFailure("close(tmp) failed: \(err)")
        }
        fdClosed = true
        if renameat(directoryFD, tmpName, directoryFD, name) != 0 {
            throw PersistenceCoreError.ioFailure("rename failed: \(unsafe String(cString: strerror(errno)))")
        }
        didRename = true
        try syncDescriptor(fd: directoryFD, path: dir, driveCache: false)
        guard trackingRevision else { return nil }
        var current = stat()
        guard unsafe fstatat(directoryFD, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              original.st_dev == current.st_dev, original.st_ino == current.st_ino,
              original.st_size == current.st_size,
              original.st_mtimespec.tv_sec == current.st_mtimespec.tv_sec,
              original.st_mtimespec.tv_nsec == current.st_mtimespec.tv_nsec else {
            throw PersistenceCoreError.ioFailure("The published replacement at \(path.path) changed before confirmation.")
        }
        return SnapshotTailOpLog.FileStamp(current)
    }

    public static func syncDirectory(_ dir: URL) throws {
        let directoryFD = open(dir.path, O_RDONLY)
        if directoryFD < 0 {
            throw PersistenceCoreError.ioFailure(
                "open(parent directory) failed: \(unsafe String(cString: strerror(errno)))"
            )
        }
        defer { _ = close(directoryFD) }
        try syncDescriptor(fd: directoryFD, path: dir, driveCache: false)
    }
}
