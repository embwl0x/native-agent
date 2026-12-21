import AppleArchive
import CryptoKit
import Foundation
import MindCore
import NativeAgentShared
import PersistenceCore
import System
// Blueprint: | `TrustBackupPersistence+OffDiskArchive.swift` | Seal the staged profile and ordered self with a Mac archive and check each member against the snapshot without extracting it |

struct OffDiskArchive: Codable, Equatable, Sendable {
    static let filename = "snapshot.aar"
    let snapshot: String
    let capturedAt: String
    let manifestSHA256: String
    let identitySHA256: String
    let archiveSHA256: String
    let sizeBytes: Int64
}

extension TrustBackupPersistence {
    static func offDiskIdentity(in root: URL, parts: [SelfInMind.Part]) throws -> String {
        let url = root.appendingPathComponent("memory/profile.json")
        let profile: JSONValue
        if try pathEntryExists(url) {
            try requireRegularFile(url, maximumBytes: nil)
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

    static func packOffDiskArchive(
        from stage: URL, to archive: URL, files: [NativeBackupIntegrityFile], snapshot: String, capturedAt: String
    ) throws -> OffDiskArchive {
        let data = stage.appendingPathComponent("data", isDirectory: true)
        let memory = data.appendingPathComponent("memory/memory.sqlite")
        try requireRegularFile(memory, maximumBytes: nil)
        let identity = try offDiskIdentity(in: data, parts: MemoryStorage.selfInBackup(at: memory))
        let manifest = try fileDigest(stage.appendingPathComponent("manifest.json"))
        guard manifest.sizeBytes <= Self.offDiskManifestByteLimit else {
            throw backupError(code: 413, "Off-disk manifest exceeds the evidence limit. No copy was committed.")
        }
        guard let keys = ArchiveHeader.FieldKeySet("TYP,PAT,MOD,MTM,DAT") else {
            throw backupError(code: 500, "Could not prepare backup archive fields.")
        }
        try ArchiveByteStream.withFileStream(path: FilePath(archive.path), mode: .writeOnly,
            options: [.create, .exclusiveCreate], permissions: [.ownerRead, .ownerWrite]) { file in
            try ArchiveByteStream.withCompressionStream(using: .lzfse, writingTo: file, threadCount: 2) { compressed in
                try ArchiveStream.withEncodeStream(writingTo: compressed, threadCount: 2) { stream in
                    try stream.writeDirectoryContents(archiveFrom: FilePath(stage.path), keySet: keys, threadCount: 2)
                }
            }
        }
        try Task.checkCancellation()
        try ArchiveByteStream.withFileStream(path: FilePath(archive.path), mode: .readOnly, options: [], permissions: []) { file in
            try ArchiveByteStream.withDecompressionStream(readingFrom: file, threadCount: 2) { compressed in
                try ArchiveStream.withDecodeStream(readingFrom: compressed, threadCount: 2) { stream in
                    try verifyArchiveMembers(stream, files: files, manifest: manifest)
                }
            }
        }
        let digest = try fileDigest(archive)
        return OffDiskArchive(snapshot: snapshot, capturedAt: capturedAt, manifestSHA256: manifest.sha256,
            identitySHA256: identity, archiveSHA256: digest.sha256, sizeBytes: digest.sizeBytes)
    }

    private static func verifyArchiveMembers(
        _ stream: ArchiveStream, files: [NativeBackupIntegrityFile], manifest: (sizeBytes: Int64, sha256: String)
    ) throws {
        var expected = ["manifest.json": manifest]
        for file in files {
            guard expected.updateValue((file.sizeBytes, file.sha256), forKey: "data/" + file.path) == nil else {
                throw backupError(code: 422, "Duplicate backup member \(file.path).")
            }
        }
        let key = ArchiveHeader.FieldKey("DAT")
        var buffer = Data(count: 1_048_576)
        while let header = try stream.readHeader() {
            try Task.checkCancellation()
            if header.entryType == .metadata { continue }
            let path = header.entryPath?.string ?? ""
            if header.entryType == .directory {
                guard header.field(forKey: key) == nil else {
                    throw backupError(code: 422, "A backup directory contains file data.")
                }
                if path.isEmpty || path == "." { continue }
                guard (path == "data" || path.hasPrefix("data/")), isValidBackupFilePath(path) else {
                    throw backupError(code: 422, "Invalid backup directory \(path.debugDescription).")
                }
                continue
            }
            guard header.entryType == .regularFile, isValidBackupFilePath(path),
                  let member = expected.removeValue(forKey: path) else {
                throw backupError(code: 422, "Unexpected backup archive member \(path).")
            }
            var remaining: UInt64 = 0
            if let field = header.field(forKey: key) {
                guard case .blob(_, let size, _) = field else { throw backupError(code: 422, "Invalid archive data for \(path).") }
                remaining = size
            }
            guard remaining == member.sizeBytes else { throw backupError(code: 422, "Wrong archive size for \(path).") }
            var hash = SHA256()
            while remaining > 0 {
                let count = min(Int(remaining), buffer.count)
                try unsafe buffer.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                    let bytes = unsafe UnsafeMutableRawBufferPointer(rebasing: raw[..<count])
                    try unsafe stream.readBlob(key: key, into: bytes)
                    unsafe hash.update(bufferPointer: UnsafeRawBufferPointer(bytes))
                }
                remaining -= UInt64(count)
            }
            guard SHA256Hex.encode(hash.finalize()) == member.sha256 else {
                throw backupError(code: 422, "Backup archive checksum mismatch for \(path).")
            }
        }
        guard expected.isEmpty else { throw backupError(code: 422, "The archive is missing \(expected.count) backup files.") }
    }
}
