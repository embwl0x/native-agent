import CryptoKit
import Darwin
import Foundation
import GRDB
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CopyFiles.swift` | What copies and exports share about files: an entry is present, confirmed absent or unreadable, digests, checked relative paths, consistent SQLite copies, durable JSON and an export registry row |

enum CopyFiles {
    static func error(_ code: Int, _ words: String) -> NSError {
        NSError(domain: "NativeAgentCopy", code: code, userInfo: [NSLocalizedDescriptionKey: words])
    }

    static func entry(_ url: URL) throws -> stat? {
        var info = stat()
        if unsafe lstat(url.path, &info) == 0 { return info }
        let code = errno
        if code == ENOENT || code == ENOTDIR { return nil }
        throw error(500, "I could not tell whether \(url.path) exists: "
            + (POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription) + ". Nothing was treated as absent.")
    }

    static func exists(_ url: URL) throws -> Bool { try entry(url) != nil }

    static func isFolder(_ url: URL) throws -> Bool { try entry(url).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false }

    static func requireFolder(_ url: URL) throws {
        guard try isFolder(url) else { throw error(422, "\(url.lastPathComponent) is not a folder.") }
    }

    static func requireFile(_ url: URL, limit: Int? = nil) throws {
        guard let info = try entry(url), info.st_mode & S_IFMT == S_IFREG else {
            throw error(422, "\(url.lastPathComponent) is not a file.")
        }
        if let limit, info.st_size > Int64(limit) {
            throw error(413, "\(url.lastPathComponent) is \(info.st_size) bytes, over the \(limit) bytes it may be.")
        }
    }

    static func smallFile(_ url: URL, limit: Int) throws -> Data? {
        guard try exists(url) else { return nil }
        try requireFile(url, limit: limit)
        return try VolumeIO.contents(of: url, options: [.mappedIfSafe])
    }

    static func digest(_ url: URL) throws -> (sizeBytes: Int64, sha256: String) {
        try VolumeIO.requireReadyForReading(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 1_048_576) }), !chunk.isEmpty {
            size += Int64(chunk.count)
            hasher.update(data: chunk)
        }
        return (size, SHA256Hex.encode(hasher.finalize()))
    }

    static func isValidPath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"), path.utf8.count <= 4_096 else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    static func isValidSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    static func copySQLite(from source: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.readonly = true
        configuration.busyMode = .immediateError
        let from = try DatabaseQueue(path: source.path, configuration: configuration)
        let to = try DatabaseQueue(path: destination.path)
        try from.backup(to: to)
        try to.close()
        try from.close()
    }

    static func writeEncoded<T: Encodable>(_ value: T, to path: URL) throws {
        try writeJSON(JSONValue.fromEncodable(value), to: path)
    }

    static func writeJSON(_ value: JSONValue, to path: URL) throws {
        try DurableFiles.writeDataAtomicDurable(value.serializedData(pretty: true), to: path)
    }

    static func exportPaths(from root: URL, to destination: URL, paths: [String], excluded: inout [String]) throws -> [String] {
        try paths.filter {
            try exportItem(from: root.appendingNativeRelativePath($0), to: destination.appendingNativeRelativePath($0),
                           relative: $0, excluded: &excluded)
        }
    }

    static func exportItem(from source: URL, to destination: URL, relative: String, excluded: inout [String]) throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return false }
        if CopyLaw.isKey(relative)
            || (relative.hasPrefix("memory/") && [".lock", ".sqlite-wal", ".sqlite-shm", ".sqlite-journal"]
                .contains(where: { source.lastPathComponent.hasSuffix($0) })) {
            excluded.append(relative)
            return false
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isDirectory == true, values.isSymbolicLink != true {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
                _ = try exportItem(from: child, to: destination.appendingPathComponent(child.lastPathComponent),
                    relative: relative + "/" + child.lastPathComponent, excluded: &excluded)
            }
        } else if relative.hasPrefix("memory/"), source.pathExtension == "sqlite", values.isSymbolicLink != true {
            try copySQLite(from: source, to: destination)
        } else {
            try fm.copyItem(at: source, to: destination)
        }
        return true
    }

    static func scopeNames(for paths: [String]) -> [String] {
        var seen: Set<String> = []
        return paths.compactMap { $0.split(separator: "/", maxSplits: 1).first.map(String.init) }.filter { seen.insert($0).inserted }
    }

    static func appendRegistryRow(_ row: JSONValue, path: URL, id: String, maxRows: Int = 200) async throws {
        try await DurableFiles.withFileLock(path) {
            var rows: [JSONValue] = []
            if try exists(path) {
                try requireFile(path)
                guard case .array(let saved) = try JSONValue.parse(Data(contentsOf: path)) else {
                    throw error(422, "\(path.lastPathComponent) must contain an array.")
                }
                rows = saved
            }
            rows = rows.filter { $0.objectValue?["id"]?.stringValue != id } + [row]
            try await DurableFiles.writeJSON(.array(Array(rows.suffix(maxRows))), to: path)
        }
    }
}
