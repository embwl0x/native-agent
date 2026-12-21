import Synchronization
import Foundation
import Darwin
import CryptoKit
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
import MindCore
import os
// Blueprint: | `TrustBackupPersistence+SnapshotValidation.swift` | Complete sealed evidence, canonical persona and contained links; an entry is present, confirmed absent or unreadable, never assumed absent; live data is compared with a snapshot by digest or by membership and modification time. |

struct NativeBackupIntegrityFile: Codable, Equatable, Sendable {
    let path: String
    let sizeBytes: Int64
    let sha256: String
}

struct NativeBackupLink: Equatable {
    let path: String
    let target: String
}

struct NativeValidatedBackupSnapshot {
    let id: String
    let dataDirectory: URL
    let copied: [String]
    let files: [NativeBackupIntegrityFile]
    let links: [NativeBackupLink]
    let reason: String
    let createdAt: String
    let manifestSHA256: String
    let personaRoot: URL
}

extension TrustBackupPersistence {
    static func validateBackupSnapshot(
        id rawID: String,
        dataRoot root: URL,
        requireRestorableAuthority: Bool = true,
        personaRoot recorded: URL? = nil
    ) throws -> NativeValidatedBackupSnapshot {
        guard let uuid = UUID(uuidString: rawID) else {
            throw Self.backupError(code: 422, "Backup id is not a UUID.")
        }
        let id = uuid.uuidString.lowercased()
        guard rawID.lowercased() == id else {
            throw Self.backupError(code: 422, "Backup id is not canonical.")
        }

        let backupRoot = root.appendingPathComponent("backups", isDirectory: true)
        let backupDir = backupRoot.appendingPathComponent(id, isDirectory: true)
        let dataDir = backupDir.appendingPathComponent("data", isDirectory: true)
        let manifestPath = backupDir.appendingPathComponent("manifest.json")
        try Self.requireRegularDirectory(backupRoot)
        try Self.requireRegularDirectory(backupDir)
        try Self.requireRegularDirectory(dataDir)
        try Self.requireRegularFile(manifestPath, maximumBytes: 16 * 1024 * 1024)

        let manifestData = try Data(contentsOf: manifestPath, options: [.mappedIfSafe])
        let manifest = try JSONValue.parse(manifestData)
        guard case .object(let object) = manifest,
              object["app"] == .string("NativeAgent"),
              object["kind"] == .string("backup"),
              object["id"] == .string(id),
              object["integrityVersion"] == .int(2),
              object["scopeVersion"] == .int(4),
              case .string(let personaPath)? = object["personaRoot"],
              case .string(let lifeID)? = object["lifeID"],
              UUID(uuidString: lifeID)?.uuidString.lowercased() == lifeID,
              case .string(let reason)? = object["reason"],
              case .string(let createdAt)? = object["createdAt"],
              case .array(let copiedValues)? = object["copied"],
              case .array(let fileValues)? = object["files"],
              case .array(let linkValues)? = object["links"], linkValues.count <= 10_000 else {
            throw Self.backupError(
                code: 422,
                "Backup manifest is missing its current identity, persona destination or integrity contract. Create a complete current NativeAgent backup."
            )
        }
        guard reason.utf8.count <= 1_000, createdAt.utf8.count <= 128 else {
            throw Self.backupError(code: 422, "Backup manifest metadata exceeds its bound.")
        }
        let live = PersistenceCore.defaultPersonaRoot(dataRoot: root).standardizedFileURL
        let personaRoot = (recorded ?? live).standardizedFileURL
        guard personaRoot.path == live.path
                || personaRoot.path == PersistenceCore.checkoutPersonaDestination(dataRoot: root)?.standardizedFileURL.path else {
            throw Self.backupError(code: 422, "The staged restore names persona destination \(personaRoot.path), which is not this data root's persona: \(live.path)")
        }
        guard personaPath == personaRoot.path else {
            throw Self.backupError(code: 422, "Backup persona destination differs from the live persona owner: \(personaRoot.path)")
        }

        var links: [NativeBackupLink] = []
        for value in linkValues {
            guard case .object(let link) = value,
                  case .string(let path)? = link["path"],
                  case .string(let target)? = link["target"],
                  Self.isValidBackupFilePath(path),
                  !target.isEmpty, target.utf8.count <= 4_096,
                  !links.contains(where: {
                      let (a, b) = ($0.path.lowercased(), path.lowercased())
                      return NativeAgentWorkspaceRoot.relativePath(b, under: a) != nil || NativeAgentWorkspaceRoot.relativePath(a, under: b) != nil
                  }) else {
                throw Self.backupError(code: 422, "Backup manifest has an invalid or overlapping link.")
            }
            links.append(NativeBackupLink(path: path, target: target))
        }

        let allowed = Set(Self.backupRelativePaths)
        var copied: [String] = []
        var copiedSet: Set<String> = []
        for value in copiedValues {
            guard case .string(let path) = value,
                  allowed.contains(path),
                  copiedSet.insert(path).inserted else {
                throw Self.backupError(code: 422, "Backup manifest has an invalid or duplicate scope member.")
            }
            let copiedSource = dataDir.appendingNativeRelativePath(path)
            guard try Self.pathEntryExists(copiedSource) else {
                throw Self.backupError(code: 422, "Backup manifest names a scope member that is absent: \(path)")
            }
            let scopeValues = try copiedSource.resourceValues(forKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
            let isDeskFile = DeskStore.journalBackupRelativePaths.contains(path)
            guard scopeValues.isSymbolicLink != true,
                  scopeValues.isRegularFile == true || (!isDeskFile && scopeValues.isDirectory == true) else {
                throw Self.backupError(code: 422, "Backup manifest names a non-regular scope member: \(path)")
            }
            copied.append(path)
        }
        for link in links {
            guard link.path.hasPrefix("memory/"), copied.contains("memory"),
                  try !Self.pathEntryExists(dataDir.appendingNativeRelativePath(link.path)),
                  Self.isBackupLinkTargetInside(link, dataRoot: root, personaRoot: personaRoot) else {
                throw Self.backupError(
                    code: 422,
                    "Backup link must sit under memory/ and point inside the data or persona root: \(link.path) -> \(link.target)"
                )
            }
        }

        guard fileValues.count <= 100_000 else {
            throw Self.backupError(code: 422, "Backup manifest contains too many files.")
        }
        var files: [NativeBackupIntegrityFile] = []
        var filePaths: Set<String> = []
        for value in fileValues {
            guard case .object(let file) = value,
                  case .string(let path)? = file["path"],
                  case .int(let sizeBytes)? = file["sizeBytes"],
                  case .string(let sha256)? = file["sha256"],
                  sizeBytes >= 0,
                  Self.isValidBackupFilePath(path),
                  Self.isValidSHA256(sha256),
                  copied.contains(where: { NativeAgentWorkspaceRoot.relativePath(path, under: $0) != nil }),
                  filePaths.insert(path).inserted else {
                throw Self.backupError(code: 422, "Backup manifest has an invalid file member.")
            }
            files.append(NativeBackupIntegrityFile(
                path: path,
                sizeBytes: sizeBytes,
                sha256: sha256
            ))
        }

        let actualFiles = try Self.backupIntegrityFiles(in: dataDir)
        guard actualFiles == files.sorted(by: { $0.path < $1.path }) else {
            throw Self.backupError(
                code: 422,
                "Backup file membership or SHA-256 integrity does not match its manifest."
            )
        }

        guard copied.contains("persona") else {
            throw Self.backupError(code: 422, "Backup does not contain the live persona scope.")
        }
        try Self.requireRegularDirectory(dataDir.appendingPathComponent("persona"))
        try Self.requireRegularFile(dataDir.appendingPathComponent("memory/memory.sqlite"), maximumBytes: nil)
        if requireRestorableAuthority {
            guard copied.contains("abilities"), copied.contains("chat/sessions.json") else {
                throw Self.backupError(code: 422,
                    "Restore requires captured current abilities and session index scopes; no restore was staged or current data replaced.")
            }
            try Self.requireRegularDirectory(dataDir.appendingPathComponent("abilities"))
            try Self.validateBackupChatSessionIndex(dataDir: dataDir)
            _ = try Self.requiredTranscriptGenerationFloor(in: dataDir)
            try Self.validateBackupTrustPolicy(dataDir: dataDir)
            try Self.validateBackupCapabilityAuthority(dataDir: dataDir)
        }
        return NativeValidatedBackupSnapshot(
            id: id,
            dataDirectory: dataDir,
            copied: copied,
            files: actualFiles,
            links: links,
            reason: reason,
            createdAt: createdAt,
            manifestSHA256: SHA256Hex.of(manifestData),
            personaRoot: personaRoot
        )
    }

    static func backupIntegrityFiles(in root: URL) throws -> [NativeBackupIntegrityFile] {
        try Self.requireRegularDirectory(root)
        let entries = try Self.backupEntries(in: root)
        var files: [NativeBackupIntegrityFile] = []
        for item in entries {
            let values = try item.resourceValues(forKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
            guard values.isSymbolicLink != true else {
                throw Self.backupError(code: 422, "Backup contains a symbolic link: \(item.lastPathComponent)")
            }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else {
                throw Self.backupError(code: 422, "Backup contains a non-regular file: \(item.lastPathComponent)")
            }
            guard let relative = NativeAgentWorkspaceRoot.relativePath(item.standardizedFileURL.path, under: root.standardizedFileURL.path), !relative
                .isEmpty else {
                throw Self.backupError(code: 422, "Backup member escapes its data directory.")
            }
            guard Self.isValidBackupFilePath(relative) else {
                throw Self.backupError(code: 422, "Backup contains an invalid relative path.")
            }
            if item.lastPathComponent.hasSuffix(".lock") { continue }
            let digest = try Self.fileDigest(item)
            files.append(NativeBackupIntegrityFile(
                path: relative,
                sizeBytes: digest.sizeBytes,
                sha256: digest.sha256
            ))
        }
        return files.sorted { $0.path < $1.path }
    }

    static func backupEntries(in root: URL) throws -> [URL] {
        try Self.requireRegularDirectory(root)
        let failure = Mutex<Error?>(nil)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, error in
                failure.withLock { $0 = error }
                return false
            }
        ) else {
            throw Self.backupError(code: 422, "Backup contents could not be enumerated: \(root.path)")
        }
        var entries: [URL] = []
        for case let item as URL in enumerator { entries.append(item) }
        if let error = failure.withLock({ $0 }) { throw error }
        return entries
    }

    static func fileDigest(_ path: URL) throws -> (sizeBytes: Int64, sha256: String) {
        try VolumeIO.requireReadyForReading(path)
        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.close() }
        return try fileDigest(handle)
    }

    static func fileDigest(_ handle: FileHandle) throws -> (sizeBytes: Int64, sha256: String) {
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 1_048_576) }), !chunk.isEmpty {
            size += Int64(chunk.count)
            hasher.update(data: chunk)
        }
        return (size, SHA256Hex.encode(hasher.finalize()))
    }

    static func backupIntegrityFileJSON(_ file: NativeBackupIntegrityFile) -> JSONValue {
        .object([
            "path": .string(file.path),
            "sizeBytes": .int(file.sizeBytes),
            "sha256": .string(file.sha256),
        ])
    }

    static func backupLinkJSON(_ link: NativeBackupLink) -> JSONValue {
        .object(["path": .string(link.path), "target": .string(link.target)])
    }

    static func copyBackupLink(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            atPath: destination.path,
            withDestinationPath: fm.destinationOfSymbolicLink(atPath: source.path)
        )
    }

    static func takeBackupLinks(in dataDir: URL) throws -> [NativeBackupLink] {
        let fm = FileManager.default
        let entries = try Self.backupEntries(in: dataDir)
        let rootPath = dataDir.standardizedFileURL.path
        var links: [NativeBackupLink] = []
        for item in entries
        where try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            guard let relative = NativeAgentWorkspaceRoot.relativePath(item.standardizedFileURL.path, under: rootPath), !relative.isEmpty else {
                throw Self.backupError(code: 422, "Backup link escapes its data directory.")
            }
            links.append(NativeBackupLink(
                path: relative,
                target: try fm.destinationOfSymbolicLink(atPath: item.path)
            ))
        }
        for link in links {
            try fm.removeItem(atPath: rootPath + "/" + link.path)
        }
        return links.sorted { $0.path < $1.path }
    }

    private static func isBackupLinkTargetInside(_ link: NativeBackupLink, dataRoot root: URL, personaRoot: URL) -> Bool {
        let base = root.appendingNativeRelativePath(link.path).deletingLastPathComponent()
        let target = link.target.hasPrefix("/")
            ? URL(fileURLWithPath: link.target)
            : base.appendingPathComponent(link.target)
        let resolved = target.resolvingSymlinksInPath().standardizedFileURL.path
        return [root, personaRoot].contains {
            let allowed = $0.resolvingSymlinksInPath().standardizedFileURL.path
            return NativeAgentWorkspaceRoot.relativePath(resolved, under: allowed) != nil
        }
    }

    static func requireRegularDirectory(_ path: URL) throws {
        let values = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw Self.backupError(code: 422, "Backup path is not a regular directory: \(path.lastPathComponent)")
        }
    }

    static func pathEntryExists(_ path: URL) throws -> Bool {
        var info = stat()
        if unsafe lstat(path.path, &info) == 0 { return true }
        let code = errno
        if code == ENOENT { return false }
        throw Self.backupError(code: 500, """
            NativeAgent could not tell whether \(path.path) exists: \(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription). \
            Nothing was treated as absent.
            """)
    }

    static func requireRegularFile(_ path: URL, maximumBytes: Int?) throws {
        let values = try path.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
        ])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw Self.backupError(code: 422, "Backup path is not a regular file: \(path.lastPathComponent)")
        }
        if let maximumBytes {
            guard let size = values.fileSize, size >= 0, size <= maximumBytes else {
                throw Self.backupError(code: 422, "Backup file exceeds its size bound: \(path.lastPathComponent)")
            }
        }
    }

    static func liveScopeMatches(_ scope: String, _ snapshot: NativeValidatedBackupSnapshot, dataRoot root: URL) throws -> Bool {
        let path = Self.backupDestination(scope, dataRoot: root)
        guard try Self.pathEntryExists(path) else { return !snapshot.copied.contains(scope) }
        guard snapshot.copied.contains(scope) else { return false }
        let values = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { return false }
        var actual: [NativeBackupIntegrityFile]
        if values.isDirectory == true {
            actual = try Self.backupIntegrityFiles(in: path).map {
                NativeBackupIntegrityFile(path: scope + "/" + $0.path, sizeBytes: $0.sizeBytes, sha256: $0.sha256)
            }
        } else {
            let digest = try Self.fileDigest(path)
            actual = [NativeBackupIntegrityFile(path: scope, sizeBytes: digest.sizeBytes, sha256: digest.sha256)]
        }
        actual.sort { $0.path < $1.path }
        return actual == snapshot.files.filter { NativeAgentWorkspaceRoot.relativePath($0.path, under: scope) != nil }
            .sorted { $0.path < $1.path }
    }

    static func liveDataUnchanged(since snapshot: NativeValidatedBackupSnapshot, dataRoot root: URL) throws -> Bool {
        guard let since = NativeTimestampFormat.parseISO8601(snapshot.createdAt) else { return false }
        func counted(_ relative: String) -> Bool {
            let name = relative.split(separator: "/").last.map(String.init) ?? relative
            return ![".lock", ".sqlite-wal", ".sqlite-shm", ".sqlite-journal"].contains(where: { name.hasSuffix($0) })
                && !Self.unbackedSenseNames.contains { NativeAgentWorkspaceRoot.relativePath(relative, under: "senses/" + $0) != nil }
        }
        let fm = FileManager.default
        var live: Set<String> = []
        for scope in Self.backupRelativePaths {
            let path = Self.backupDestination(scope, dataRoot: root, personaRoot: snapshot.personaRoot)
            guard try Self.pathEntryExists(path) else { continue }
            let isDirectory = try fm.attributesOfItem(atPath: path.path)[.type] as? FileAttributeType == .typeDirectory
            let base = path.standardizedFileURL.path
            let entries = try isDirectory ? Self.backupEntries(in: path) : [path]
            for entry in entries {
                let attributes = try fm.attributesOfItem(atPath: entry.path)
                guard attributes[.type] as? FileAttributeType != .typeDirectory else { continue }
                guard let inner = isDirectory ? NativeAgentWorkspaceRoot.relativePath(entry.standardizedFileURL.path, under: base) : "" else {
                    return false
                }
                let relative = inner.isEmpty ? scope : scope + "/" + inner
                guard counted(relative) else { continue }
                guard let modified = attributes[.modificationDate] as? Date, modified <= since else { return false }
                live.insert(relative)
            }
        }
        return live == Set((snapshot.files.map(\.path) + snapshot.links.map(\.path)).filter(counted))
    }

    static func isValidBackupFilePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains("\\"),
              path.utf8.count <= 4_096 else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    static func isValidSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    static func backupError(code: Int, _ description: String) -> NSError {
        NSError(domain: "NativeAgentBackup", code: code, userInfo: [
            NSLocalizedDescriptionKey: description,
        ])
    }

    public static func writeCodableJSON<T: Encodable>(_ value: T, to path: URL) throws {
        let json = try JSONValue.fromEncodable(value)
        try writeJSONValue(json, to: path)
    }

    public static func writeJSONValue(_ value: JSONValue, to path: URL) throws {
        let data = try value.serializedData(pretty: true)
        try DurableFiles.writeDataAtomicDurable(data, to: path)
    }

    private static func validateBackupChatSessionIndex(dataDir: URL) throws {
        for file in try ChatSessionRetention.archivedTranscripts(dataRoot: dataDir).values.flatMap({ $0 }) {
            try Self.requireRegularFile(file, maximumBytes: nil)
        }
        let source = dataDir.appendingNativeRelativePath("chat/sessions.json")
        guard try Self.pathEntryExists(source) else { return }
        _ = try ChatSessionIndexFile.loadObjectRowsForMutation(at: source)
    }

    private static func validateBackupTrustPolicy(dataDir: URL) throws {
        let source = dataDir.appendingNativeRelativePath("trust/policy.json")
        guard try Self.pathEntryExists(source) else { return }
        let defaults = TrustCenter(dataRoot: dataDir).defaultTrustPolicy()
        _ = try TrustCenter.loadRawPolicyChecked(at: source, defaults: defaults)
    }

    private static func validateBackupCapabilityAuthority(dataDir: URL) throws {
        guard try Self.pathEntryExists(dataDir) else { return }
        let sources = dataDir.appendingNativeRelativePath("catalog/sources/sources.json")
        let roots = dataDir.appendingNativeRelativePath("catalog/trust/roots.json")
        _ = try CapabilityCatalogStoreReader.loadCatalogSourcesChecked(at: sources)
        _ = try CapabilityCatalogStoreReader.loadCapabilityTrustRootsChecked(at: roots)
    }
}
