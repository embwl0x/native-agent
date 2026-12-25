import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramUpdateInbox+Repair.swift` | Say which claim or index an inbox cannot read; preserve damaged claims and rebuild admission without replaying uncertain updates |

extension TelegramUpdateInbox {
    public static func repair(dataRoot: URL, inbox: String) async throws -> JSONValue {
        let root = dataRoot.appendingPathComponent("telegram", isDirectory: true).resolvingSymlinksInPath()
        let directory = dataRoot.appendingPathComponent(inbox, isDirectory: true).standardizedFileURL
        guard let tail = NativeAgentWorkspaceRoot.relativePath(directory.resolvingSymlinksInPath().path, under: root.path), !tail.isEmpty,
              directory.lastPathComponent == "update_inbox" || directory.lastPathComponent.hasSuffix(".inbox"),
              try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw ToolFailureError("Pass the existing Telegram inbox path named by the failure.", argumentPath: "inbox", effects: .none)
        }
        let store = Self(directory: directory, dataRoot: dataRoot)
        do {
            return try await DurableFiles.withFileLock(store.indexPath) {
                try await store.repairClaimsLocked()
            }
        } catch is CancellationError { throw CancellationError() }
        catch let refusal as ToolFailureError { throw refusal }
        catch { throw store.repairFailure(error, dataRoot: dataRoot, effects: .unknown) }
    }

    func damage() async throws -> ToolFailureError? {
        guard try !claimFiles().isEmpty else { return nil }
        do {
            let index = try await DurableFiles.withFileLock(indexPath) { try await loadIndex() }
            return index.entries.values.filter { $0.damaged == true && FileManager.default.fileExists(atPath: claimPath(updateId: $0.updateId).path) }
                .map(\.updateId).min().map {
                    repairFailure(TelegramUpdateInboxError.malformedClaim(claimPath(updateId: $0).lastPathComponent), dataRoot: dataRoot)
                }
        } catch let error as TelegramUpdateInboxError { return repairFailure(error, dataRoot: dataRoot) }
    }

    static func claimID(_ url: URL) -> Int? {
        guard url.pathExtension == "json" else { return nil }
        return Int(url.deletingPathExtension().lastPathComponent)
    }

    static func archivedClaimID(_ url: URL) -> Int? {
        let parts = url.lastPathComponent.components(separatedBy: ".json.damaged-")
        guard parts.count == 2, Int64(parts[1]) != nil else { return nil }
        return Int(parts[0])
    }

    private func repairClaimsLocked() async throws -> JSONValue {
        let files = try claimFiles().sorted { $0.lastPathComponent < $1.lastPathComponent }
        var claims: [TelegramUpdateClaim] = []
        var archivedIDs = Set(files.compactMap(Self.archivedClaimID))
        var damaged: [(file: URL, archive: URL)] = []
        var missing: Set<Int> = []
        let originalIndex: Data?
        do { originalIndex = try Data(contentsOf: indexPath) }
        catch let error as CocoaError where error.isFileAbsent { originalIndex = nil }
        let (oldIndex, damagedEntries) = try recoverIndex(originalIndex)
        let priorFences = Set(oldIndex.entries.values.filter { $0.damaged == true }.map(\.updateId))
        archivedIDs.formUnion(priorFences)

        for file in files {
            guard let id = Self.claimID(file) else { continue }
            do {
                let claim = try decodeClaim(at: file)
                if !priorFences.contains(id) { claims.append(claim) }
            }
            catch let error as TelegramUpdateInboxError {
                if case .unavailableClaim = error { throw error }
                let archive = try DurableFiles.preserveDamagedFile(at: file)
                damaged.append((file, archive))
                archivedIDs.insert(id)
            }
        }
        var index = InboxClaimIndex(claims: claims)
        for entry in oldIndex.entries.values where index.entries[entry.updateId] == nil {
            if archivedIDs.insert(entry.updateId).inserted { missing.insert(entry.updateId) }
        }
        for id in damagedEntries.values.flatMap({ $0 }) where index.entries[id] == nil {
            if archivedIDs.insert(id).inserted { missing.insert(id) }
        }
        for id in archivedIDs where index.entries[id] == nil {
            index.entries[id] = oldIndex.entries[id]?.setAside ?? .init(updateId: id, phase: .quarantined, damaged: true)
        }

        var preservedIndex: URL?
        if originalIndex == nil || !damagedEntries.isEmpty || oldIndex.entries != index.entries {
            if originalIndex != nil { preservedIndex = try DurableFiles.preserveDamagedFile(at: indexPath) }
            try await writeIndex(index)
        }
        for item in damaged { try FileManager.default.removeItem(at: item.file) }
        if !damaged.isEmpty { try DurableFiles.syncDirectory(directory) }

        var pieces = damaged.map { RepairAnswer.Piece(name: $0.file.lastPathComponent, preserved: $0.archive.path) }
        pieces += missing.sorted().map { RepairAnswer.Piece(name: claimPath(updateId: $0).lastPathComponent, reason: "missing") }
        pieces += damagedEntries.keys.sorted().map { RepairAnswer.Piece(name: $0, reason: "invalid index entry") }
        return try RepairAnswer(detail: "Telegram admission was checked. Readable claims were kept. Unavailable claims remain quarantined with unknown effects and block reply recovery that would need a new claim.",
                                kept: claims.count, setAside: pieces, preserved: preservedIndex?.path)
            .told(wrote: preservedIndex != nil || originalIndex == nil || !damaged.isEmpty)
    }

    private func recoverIndex(_ original: Data?) throws -> (InboxClaimIndex, [String: Set<Int>]) {
        guard let original else { return (InboxClaimIndex(), [:]) }
        if let checked = try? JSONDecoder().decode(InboxClaimIndex.self, from: original), checked.isValid { return (checked, [:]) }
        let refusal = ToolFailureError("The saved Telegram index does not identify every claim it fenced. Its bytes and claims were kept in place because rebuilding could replay updates.",
            effects: .none, owner: indexPath.path, status: .refused)
        guard let fields = (try? JSONValue.parse(original))?.objectValue, fields["schemaVersion"] == .int(1),
              let entries = fields["entries"]?.objectValue else { throw refusal }
        var readable = InboxClaimIndex()
        var damaged: [String: Set<Int>] = [:]
        let decoder = JSONDecoder()
        for (key, value) in entries {
            if let id = Int(key), String(id) == key,
               let entry = try? decoder.decode(InboxClaimIndex.Entry.self, from: value.serializedData(pretty: false)), entry.isValid(for: id) {
                readable.entries[id] = entry
            } else {
                var ids = Set([Int(key)].compactMap { $0 })
                if case .int(let raw)? = value.objectValue?["updateId"], let id = Int(exactly: raw) { ids.insert(id) }
                guard !ids.isEmpty else { throw refusal }
                damaged[key] = ids
            }
        }
        return (readable, damaged)
    }
}
