import AppleArchive
import CryptoKit
import Darwin
import Foundation
import MindCore
import NativeAgentShared
import PersistenceCore
import System
// Blueprint: | `CopyArchive.swift` | One pack: its manifest first, then the files no earlier copy holds; read once, member by member, each checked against the manifest that names it |

enum CopyArchive {
    private static var data: ArchiveHeader.FieldKey { ArchiveHeader.FieldKey("DAT") }

    static func identity(in root: URL, parts: [SelfInMind.Part]) throws -> String {
        let url = root.appendingPathComponent("memory/profile.json")
        let profile: JSONValue
        if try CopyFiles.exists(url) {
            try CopyFiles.requireFile(url)
            let bytes = try VolumeIO.contents(of: url)
            if case .object(var fields)? = try? JSONValue.parse(bytes) {
                fields["updatedAt"] = nil
                profile = .object(fields)
            } else {
                profile = .string(SHA256Hex.of(bytes))
            }
        } else {
            profile = .null
        }
        let ordered = parts.map { JSONValue.array([.string($0.persona), .string($0.document), .string($0.text)]) }
        return try JSONValue.array([profile, .array(ordered)]).serializedSHA256()
    }

    static func pack(manifest: Data, stage: URL, to archive: URL) throws {
        guard let keys = ArchiveHeader.FieldKeySet("TYP,PAT,MOD,MTM,DAT") else {
            throw CopyFiles.error(500, "The copy's archive could not be prepared.")
        }
        try ArchiveByteStream.withFileStream(path: FilePath(archive.path), mode: .writeOnly,
            options: [.create, .exclusiveCreate], permissions: [.ownerRead, .ownerWrite]) { file in
            try ArchiveByteStream.withCompressionStream(using: .lzfse, writingTo: file, threadCount: 2) { compressed in
                try ArchiveStream.withEncodeStream(writingTo: compressed, threadCount: 2) { stream in
                    let header = ArchiveHeader()
                    header.append(.uint(key: ArchiveHeader.FieldKey("TYP"), value: UInt64(ArchiveHeader.EntryType.regularFile.rawValue)))
                    header.append(.string(key: ArchiveHeader.FieldKey("PAT"), value: CopyManifest.filename))
                    header.append(.uint(key: ArchiveHeader.FieldKey("MOD"), value: 0o600))
                    header.append(.blob(key: data, size: UInt64(manifest.count), offset: 0))
                    try stream.writeHeader(header)
                    try unsafe manifest.withUnsafeBytes { try unsafe stream.writeBlob(key: data, from: $0) }
                    try stream.writeDirectoryContents(archiveFrom: FilePath(stage.path), keySet: keys, threadCount: 2)
                }
            }
        }
    }

    private static func read<Value>(_ archive: URL, _ body: (ArchiveStream) throws -> Value) throws -> Value {
        try VolumeIO.requireReadyForReading(archive)
        return try ArchiveByteStream.withFileStream(path: FilePath(archive.path), mode: .readOnly, options: [], permissions: []) { file in
            try ArchiveByteStream.withDecompressionStream(readingFrom: file, threadCount: 2) { compressed in
                try ArchiveStream.withDecodeStream(readingFrom: compressed, threadCount: 2) { try body($0) }
            }
        }
    }

    private static func drain(
        _ stream: ArchiveStream, _ header: ArchiveHeader, buffer: inout Data, receive: (UnsafeRawBufferPointer) throws -> Void = { _ in }
    ) throws {
        guard case .blob(_, var remaining, _)? = header.field(forKey: data) else { return }
        while remaining > 0 {
            try Task.checkCancellation()
            let count = Int(min(remaining, UInt64(buffer.count)))
            try unsafe buffer.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                let bytes = unsafe UnsafeMutableRawBufferPointer(rebasing: raw[..<count])
                try unsafe stream.readBlob(key: data, into: bytes)
                try unsafe receive(UnsafeRawBufferPointer(bytes))
            }
            remaining -= UInt64(count)
        }
    }

    static func manifest(in archive: URL, receipt: CopyReceipt) throws -> CopyManifest {
        let found = try read(archive) { stream -> Data? in
            var buffer = Data(count: 1_048_576)
            while let header = try stream.readHeader() {
                try Task.checkCancellation()
                let wanted = header.entryType == .regularFile && header.entryPath?.string == CopyManifest.filename
                var bytes = Data()
                try unsafe drain(stream, header, buffer: &buffer) { chunk in
                    guard wanted else { return }
                    guard bytes.count + chunk.count <= CopyManifest.byteLimit else {
                        throw CopyFiles.error(413, "The copy's list of files is over \(CopyManifest.byteLimit) bytes.")
                    }
                    unsafe bytes.append(contentsOf: chunk)
                }
                if wanted { return bytes }
            }
            return nil
        }
        guard let found, SHA256Hex.of(found) == receipt.manifestSHA256 else {
            throw CopyFiles.error(422, "The copy's list of files does not match its record.")
        }
        return try CopyManifest.decode(found)
    }

    static func verify(_ archive: URL, rows: [CopyRow]) throws {
        var expected = Dictionary(rows.map { ("data/" + $0.path, $0) }, uniquingKeysWith: { first, _ in first })
        try read(archive) { stream in
            var buffer = Data(count: 1_048_576)
            while let header = try stream.readHeader() {
                try Task.checkCancellation()
                guard header.entryType == .regularFile, let path = header.entryPath?.string, path != CopyManifest.filename else { continue }
                guard let row = expected.removeValue(forKey: path) else {
                    throw CopyFiles.error(422, "The archive holds \(path), which its list does not name.")
                }
                try unsafe checked(stream, header, row: row, buffer: &buffer) { _ in }
            }
        }
        guard expected.isEmpty else { throw CopyFiles.error(422, "The archive is missing \(expected.count) of its files.") }
    }

    private static func checked(
        _ stream: ArchiveStream, _ header: ArchiveHeader, row: CopyRow, buffer: inout Data, receive: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        var hash = SHA256()
        var size: Int64 = 0
        try unsafe drain(stream, header, buffer: &buffer) { chunk in
            unsafe hash.update(bufferPointer: chunk)
            size += Int64(chunk.count)
            try unsafe receive(chunk)
        }
        guard size == row.sizeBytes, SHA256Hex.encode(hash.finalize()) == row.sha256 else {
            throw CopyFiles.error(422, "\(row.path) in the copy does not match its checksum.")
        }
    }

    static func unpack(_ archive: URL, rows: [CopyRow], into life: URL, wrote: (Int64) -> Void) throws {
        var wanted = Dictionary(rows.map { ("data/" + $0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let modeKey = ArchiveHeader.FieldKey("MOD")
        try read(archive) { stream in
            var buffer = Data(count: 1_048_576)
            while !wanted.isEmpty, let header = try stream.readHeader() {
                try Task.checkCancellation()
                guard header.entryType == .regularFile, let path = header.entryPath?.string,
                      let row = wanted.removeValue(forKey: path) else {
                    try unsafe drain(stream, header, buffer: &buffer)
                    continue
                }
                var mode = row.mode ?? 0o600
                if row.mode == nil, case .uint(_, let stored)? = header.field(forKey: modeKey) { mode = Int(stored & 0o777) }
                let destination = life.appendingNativeRelativePath(row.path)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let fd = unsafe Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                try unsafe checked(stream, header, row: row, buffer: &buffer) { try unsafe handle.write(contentsOf: Data($0)) }
                try CopyStamp.settle(fd, mode: mode, stamp: row.stamp)
                try handle.close()
                wrote(row.sizeBytes)
            }
        }
        guard wanted.isEmpty else {
            throw CopyFiles.error(422, "A part of the copy is missing \(wanted.count) files it should hold, \(wanted.keys.min()?.dropFirst(5) ?? "") among them.")
        }
    }
}

enum CopyStamp {
    static func of(_ info: stat) -> String {
        func nanoseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec) }
        return "\(info.st_ino):\(info.st_size):\(nanoseconds(info.st_mtimespec)):\(nanoseconds(info.st_ctimespec))"
    }

    static func modified(_ stamp: String) -> timespec? {
        let parts = stamp.split(separator: ":")
        guard parts.count == 4, let nanoseconds = Int64(parts[2]), nanoseconds >= 0 else { return nil }
        return timespec(tv_sec: Int(nanoseconds / 1_000_000_000), tv_nsec: Int(nanoseconds % 1_000_000_000))
    }

    static func settle(_ fd: Int32, mode: Int, stamp: String?) throws {
        guard fchmod(fd, mode_t(mode & 0o777) | 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard let modified = stamp.flatMap(Self.modified) else { return }
        let times = [modified, modified]
        guard unsafe futimens(fd, times) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
