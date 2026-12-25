import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Files.swift` | The files under the Mac's messages: each named with its size and hash, owed in the store until the zone has it, the newest conversation's first, one that fails holds back no other, one larger than the zone takes goes as a smaller copy, named so, once that is made, and one no longer shown leaves its number empty and the zone |

extension ZoneHand {
    private struct FileOwed: Sendable {
        let session: String
        let name: String
        let url: URL
        let file: ZoneMessage.File
    }

    private static let largestFile = 50 * 1024 * 1024
    private static let owedFile = "file."
    private static let owedSmaller = "smaller."

    @concurrent
    static func manifest(_ known: [ZoneMessage.File]?, _ attachments: [PersistedAttachment],
                         keeping ending: String?) async -> [ZoneMessage.File]? {
        let known = known ?? []
        let files = known.map { file -> ZoneMessage.File in
            guard let held = attachments.first(where: { $0.id == file.attachment }) else {
                return file.attachment == ending ? file : .vacant
            }
            return file.sha256.isEmpty ? Self.file(held) ?? file : file
        } + attachments.filter { held in !known.contains { $0.attachment == held.id } }.compactMap(Self.file)
        return files.isEmpty ? nil : files
    }

    func vacated(_ files: [ZoneMessage.File]?, of message: String, _ road: Road) throws -> [String] {
        try (files ?? []).enumerated().filter(\.element.isVacant).map { ZoneName.file($0.offset, of: message) }
            .filter { try road.store.laid($0) != nil }
    }

    private static func file(_ attachment: PersistedAttachment) -> ZoneMessage.File? {
        guard let path = attachment.path, let going = going(path), let facts = try? FileManager.default.attributesOfItem(atPath: going.path),
              facts[.type] as? FileAttributeType == .typeRegular, let size = (facts[.size] as? NSNumber)?.intValue, size > 0,
              let data = try? Data(contentsOf: going, options: .mappedIfSafe) else { return nil }
        return .init(attachment: attachment.id, name: attachment.name ?? "", bytes: data.count, sha256: SHA256Hex.of(data))
    }

    static func going(_ path: String) -> URL? {
        let file = URL(fileURLWithPath: path)
        return KeptCopy.fits(file, within: largestFile) ? file : KeptCopy.smaller(of: file, within: largestFile)
    }

    static func smaller(_ row: ChatMessageRecord) -> ChatMessageRecord {
        guard let held = row.metadata?.attachments else { return row }
        var row = row
        row.metadata?.attachments = held.map { attachment in
            guard let path = attachment.path, let going = going(path), going.path != path else { return attachment }
            var named = attachment
            named.name = going.deletingPathExtension().lastPathComponent + " (smaller copy)." + going.pathExtension
            return named
        }
        return row
    }

    func oweSmaller(_ attachments: [PersistedAttachment], of message: String, in session: String, _ road: Road) throws {
        for attachment in attachments {
            guard let path = attachment.path, Self.going(path) == nil else { continue }
            try road.store.setNote(Self.owedSmaller + message + "." + attachment.id, [message, session, path].joined(separator: "\n"))
            wake("files")
        }
    }

    private func makeSmaller(_ road: Road) async throws {
        for (key, owed) in try road.store.notes(Self.owedSmaller) {
            let parts = owed.split(separator: "\n", maxSplits: 2).map(String.init)
            if parts.count == 3, await KeptCopy.fitting(URL(fileURLWithPath: parts[2]), within: Self.largestFile) != nil {
                guard self.road === road else { return }
                if var laid = try road.store.laid(parts[0])?.laid {
                    laid.digest = ZoneStore.Laid.owed
                    try road.store.noteLaid([laid], in: parts[1])
                    changed(session: parts[1])
                }
            }
            try road.store.setNote(key, nil)
        }
    }

    func attach(_ whole: PersistedAttachment, to body: inout ZoneMessage, of name: String, _ road: Road) throws {
        guard let path = whole.path, let file = Self.file(whole) else { return }
        var files = body.files ?? []
        let index = files.firstIndex { $0.attachment == whole.id } ?? files.count
        if index == files.count { files.append(file) }
        body.files = files
        try owe(ZoneName.file(index, of: name), at: path, road)
    }

    func owe(_ file: String, at path: String, _ road: Road) throws {
        guard try road.store.laid(file) == nil else { return letGo(path) }
        try road.store.setNote(Self.owedFile + file, path)
        wake("files")
    }

    func layFilesOwed(_ road: Road) async throws -> Bool {
        var failed: Set<String> = []
        while self.road === road, let owed = try nextFile(road, besides: failed) {
            do { try await lay(owed, road) }
            catch ZoneFailure.missing {
                try await layAgain(road)
                return false
            } catch {
                if DeviceSyncError.retryAfter(error) != nil { throw error }
                failed.insert(owed.name)
                nativeLog("[iCloudBridge] a file could not be laid for the phone: %@", error.localizedDescription)
            }
        }
        if self.road === road { try await makeSmaller(road) }
        return !failed.isEmpty
    }

    private func nextFile(_ road: Road, besides failed: Set<String>) throws -> FileOwed? {
        let ranks = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var next: (rank: Int, owed: FileOwed)?
        for (key, path) in try road.store.notes(Self.owedFile) {
            let name = String(key.dropFirst(Self.owedFile.count))
            guard !failed.contains(name) else { continue }
            guard let (message, index) = ZoneName.holder(of: name), let holder = try road.store.laid(message), let session = holder.session,
                  let files = holder.laid.extra?.files, files.indices.contains(index), !files[index].isVacant,
                  FileManager.default.isReadableFile(atPath: path) else {
                try road.store.setNote(key, nil)
                continue
            }
            let rank = ranks[session] ?? .max
            if let next, next.rank <= rank { continue }
            next = (rank, FileOwed(session: session, name: name, url: URL(fileURLWithPath: path), file: files[index]))
        }
        return next?.owed
    }

    private func lay(_ owed: FileOwed, _ road: Road) async throws {
        let thing = ZoneThing(name: owed.name, kind: .file, pen: .agent, session: owed.session, body: try ZoneThing.text(owed.file),
                              file: owed.url).sealed(with: road.secret)
        try await road.transport.saveZone([thing], in: road.zone)
        guard self.road === road else { throw ZoneFailure.missing }
        if let (message, index) = ZoneName.holder(of: owed.name), let files = try road.store.laid(message)?.laid.extra?.files,
           files.indices.contains(index), files[index] == owed.file {
            try road.store.noteLaid([.init(name: owed.name, digest: owed.file.sha256)], in: owed.session)
        } else {
            try await road.transport.saveZone([], removing: [owed.name], in: road.zone)
        }
        try road.store.setNote(Self.owedFile + owed.name, nil)
        letGo(owed.url.path)
    }

    private func letGo(_ path: String) {
        guard URL(fileURLWithPath: path).deletingLastPathComponent().path == wholeWords.path else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    nonisolated var wholeWords: URL {
        ICloudSyncStatePaths.stateDirectory(dataRoot: sync.dataRoot).appendingPathComponent("whole", isDirectory: true)
    }
}
