import Darwin
import Foundation
import NativeAgentShared
// Blueprint: | `DurableFiles+Replacing.swift` | The one atomic writer: a file is staged beside the one it replaces, cloned from it where the volume can, flushed and renamed over it. It takes the whole new bytes, or cuts a known revision short |

extension DurableFiles {
    private typealias Source = (file: FileHandle, info: stat)

    @discardableResult
    package static func atomicWrite(_ data: Data, to path: URL, fullFlush: Bool = false,
                                    trackingRevision: Bool = false, privateFile: Bool = false,
                                    cloningExisting: Bool = true) throws -> SnapshotTailOpLog.FileStamp? {
        let source = try? (cloningExisting && !privateFile ? opened(path) : nil)
        return try replace(path, from: source, fullFlush: fullFlush, trackingRevision: trackingRevision, privateFile: privateFile) { fd, cloned in
            let kept = try matching(data, in: fd, upTo: min(cloned ?? 0, data.count))
            try put(data.dropFirst(kept), in: fd, at: kept)
            return data.count
        }
    }

    package static func cut(_ path: URL, to size: Int, from revision: SnapshotTailOpLog.FileStamp) throws -> SnapshotTailOpLog.FileStamp {
        let source = try opened(path.resolvingSymlinksInPath())
        guard size >= 0, size <= Int(source.info.st_size), SnapshotTailOpLog.FileStamp(source.info) == revision,
              SnapshotTailOpLog.fileStamp(path) == revision else {
            throw PersistenceCoreError.ioFailure("\(path.path) changed before its torn last line could be cut.")
        }
        let written = try replace(path, from: source, fullFlush: true, trackingRevision: true, privateFile: false) { fd, cloned in
            if cloned == nil { try carry(0..<size, of: source.file, into: fd) }
            guard SnapshotTailOpLog.fileStamp(path) == revision else {
                throw PersistenceCoreError.ioFailure("\(path.path) changed before its torn last line could be cut.")
            }
            return size
        }
        guard let written else { throw PersistenceCoreError.ioFailure("Cannot identify replacement for \(path.path)") }
        return written
    }

    private static func replace(_ path: URL, from source: Source?, fullFlush: Bool, trackingRevision: Bool, privateFile: Bool,
                                filling: (_ fd: Int32, _ cloned: Int?) throws -> Int) throws -> SnapshotTailOpLog.FileStamp? {
        let dir = path.deletingLastPathComponent()
        let name = path.lastPathComponent
        let directoryFD = open(dir.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directoryFD >= 0 else {
            throw PersistenceCoreError.ioFailure("open(parent directory) failed: \(unsafe String(cString: strerror(errno)))")
        }
        defer { _ = close(directoryFD) }
        let tmpName = ".\(UUID().uuidString.lowercased()).tmp"
        let tmpPath = dir.appendingPathComponent(tmpName)

        let cloned = source.map { source in
            (source.info.st_mode & (0o7777 & ~0o600)) == 0 && source.info.st_uid == geteuid()
                && fclonefileat(source.file.fileDescriptor, directoryFD, tmpName, 0) == 0
        } ?? false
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
        let size = try filling(fd, cloned ? Int(base.st_size) : nil)
        if cloned, Int(base.st_size) != size, ftruncate(fd, off_t(size)) != 0 {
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

    private static func matching(_ data: Data, in fd: Int32, upTo end: Int) throws -> Int {
        guard end > 0 else { return 0 }
        var kept = 0, chunk = [UInt8](repeating: 0, count: min(end, 1 << 20))
        return try unsafe data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            while kept < end {
                let want = min(chunk.count, end - kept)
                let got = unsafe chunk.withUnsafeMutableBytes { unsafe pread(fd, $0.baseAddress, want, off_t(kept)) }
                if got < 0 {
                    if errno == EINTR { continue }
                    throw PersistenceCoreError.ioFailure("read(tmp) failed: \(unsafe String(cString: strerror(errno)))")
                }
                guard got > 0 else { return kept }
                let same = unsafe chunk.withUnsafeBytes { unsafe memcmp($0.baseAddress!, raw.baseAddress!.advanced(by: kept), got) } == 0
                if same { kept += got; continue }
                var index = 0
                while index < got, unsafe chunk[index] == raw[kept + index] { index += 1 }
                return kept + index
            }
            return kept
        }
    }

    private static func carry(_ range: Range<Int>, of source: FileHandle, into fd: Int32) throws {
        guard !range.isEmpty else { return }
        var chunk = Data(count: min(1 << 20, range.count)), copied = 0
        while copied < range.count {
            let want = min(chunk.count, range.count - copied)
            let got = unsafe chunk.withUnsafeMutableBytes { unsafe pread(source.fileDescriptor, $0.baseAddress, want, off_t(range.lowerBound + copied)) }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else {
                throw PersistenceCoreError.ioFailure("read(original) failed: \(got == 0 ? "file shortened" : unsafe String(cString: strerror(errno)))")
            }
            try put(chunk.prefix(got), in: fd, at: range.lowerBound + copied)
            copied += got
        }
    }

    private static func put(_ data: Data, in fd: Int32, at start: Int) throws {
        try unsafe data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var written = 0
            while written < raw.count {
                let count = unsafe pwrite(fd, raw.baseAddress!.advanced(by: written), raw.count - written, off_t(start + written))
                if count < 0 {
                    if errno == EINTR { continue }
                    throw PersistenceCoreError.ioFailure("write(tmp) failed: \(unsafe String(cString: strerror(errno)))")
                }
                guard count > 0 else { throw PersistenceCoreError.ioFailure("write(tmp) made no progress") }
                written += count
            }
        }
    }
}
