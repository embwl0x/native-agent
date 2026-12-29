import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Files.swift` | The files under the Mac's messages: each pinned when its size and hash are read, owed in the store until the zone has it, the newest conversation's first, one that fails holds back no other, one larger than the zone takes goes as a smaller copy, named so, once that is made, and one no longer shown leaves its number empty and the zone |

extension ZoneHand {
    private struct FileOwed: Sendable {
        let session: String
        let name: String
        let path: String
        let file: ZoneMessage.File
    }

    static let largestFile = 50 * 1024 * 1024
    private static let owedFile = "file."
    private static let owedSmaller = "smaller."

    struct Upload: Sendable {
        let path: String
        let digest: String
        let preview: TranscriptAttachmentPreview?
    }

    struct Manifest: Sendable {
        var shown: [PersistedAttachment]
        var files: [ZoneMessage.File]?
        var uploads: [Int: Upload] = [:]
        var waiting: [PersistedAttachment] = []
        var failures: [(String, any Error)] = []
    }

    private static func snapshot(_ name: String, digest: String, in folder: URL) -> URL {
        folder.appendingPathComponent(SHA256Hex.of(utf8: name + "\n" + digest) + ".upload")
    }

    @concurrent
    static func manifest(_ known: [ZoneMessage.File]?, _ attachments: [PersistedAttachment],
                         keeping ending: String?, of message: String, in folder: URL,
                         laid: [String: ZoneStore.Laid] = [:], live: [Int: Upload] = [:]) async -> Manifest {
        var result = Manifest(shown: attachments)
        var files = (known ?? []).map { file in
            file.attachment == ending || attachments.contains(where: { $0.id == file.attachment }) ? file : ZoneMessage.File.vacant
        }
        for index in attachments.indices {
            let held = attachments[index]
            result.shown[index].preview = nil
            guard let path = held.path, !path.isEmpty else { continue }
            let slot = files.firstIndex { $0.attachment == held.id } ?? files.count
            let existing = slot < files.count && !files[slot].sha256.isEmpty ? files[slot] : nil
            if let existing {
                if !existing.name.isEmpty { result.shown[index].name = existing.name }
                if let selected = live[slot], selected.digest == existing.sha256 {
                    result.shown[index].preview = selected.preview
                    result.uploads[slot] = selected
                    continue
                }
            }
            let name = ZoneName.file(slot, of: message)
            let pinned = existing.map { snapshot(name, digest: $0.sha256, in: folder) }
            let source = pinned.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? URL(fileURLWithPath: path)
            do {
                guard let going = try KeptCopy.ready(source, within: largestFile) else {
                    if existing == nil { result.waiting.append(held) }
                    continue
                }
                var shown = result.shown[index]
                if existing == nil, going.path != path {
                    shown.name = going.deletingPathExtension().lastPathComponent + " (smaller copy)." + going.pathExtension
                }
                let (file, bytes) = try Self.file(shown, at: going)
                if let existing {
                    guard existing.sha256 == file.sha256, existing.bytes == file.bytes else { throw KeptCopy.Changed() }
                }
                let sent = laid[name]?.digest == file.sha256
                let copy = snapshot(name, digest: file.sha256, in: folder)
                let upload = going.deletingLastPathComponent().path == folder.path ? going : copy
                if !sent, upload != going {
                    try DurableFiles.writeDataAtomicDurable(bytes, to: upload)
                }
                if existing == nil {
                    if slot == files.count { files.append(file) } else { files[slot] = file }
                }
                if TranscriptAttachmentKind(type: shown.type) == .image || shown.shape != nil {
                    let type = going == pinned ? URL(fileURLWithPath: shown.name ?? path).pathExtension : going.pathExtension
                    shown.preview = await TranscriptAttachmentPreview(verified: bytes, type: type)
                }
                if !sent || going == upload {
                    result.uploads[slot] = Upload(path: upload.path, digest: file.sha256, preview: shown.preview)
                }
                result.shown[index] = shown
            } catch {
                if existing == nil { result.waiting.append(held) }
                if existing == nil || laid[name]?.digest != existing?.sha256 {
                    result.failures.append(("conversation file " + (held.name ?? held.id), error))
                }
            }
        }
        result.files = files.isEmpty ? nil : files
        return result
    }

    func vacated(_ files: [ZoneMessage.File]?, of message: String, _ road: Road) throws -> [String] {
        try (files ?? []).enumerated().filter(\.element.isVacant).map { ZoneName.file($0.offset, of: message) }
            .filter { try road.store.laid($0) != nil }
    }

    private static func file(_ attachment: PersistedAttachment, at url: URL) throws -> (ZoneMessage.File, Data) {
        let (data, digest) = try KeptCopy.verified(url)
        guard data.count <= largestFile else { throw KeptCopy.Changed() }
        return (.init(attachment: attachment.id, name: attachment.name ?? "", bytes: data.count, sha256: digest), data)
    }

    func oweSmaller(_ attachments: [PersistedAttachment], of message: String, in session: String, _ road: Road) throws {
        for attachment in attachments {
            guard let path = attachment.path else { continue }
            try road.store.setNote(Self.owedSmaller + message + "." + attachment.id, [message, session, path].joined(separator: "\n"))
            wake("files")
        }
    }

    private func makeSmaller(_ road: Road) async throws -> Bool {
        var failed = false
        for (key, owed) in try road.store.notes(Self.owedSmaller) {
            let parts = owed.split(separator: "\n", maxSplits: 2).map(String.init)
            guard parts.count == 3 else {
                await note("conversation files", CocoaError(.fileReadCorruptFile))
                continue
            }
            let ready: URL?
            do { ready = try await KeptCopy.fitting(URL(fileURLWithPath: parts[2]), within: Self.largestFile) }
            catch {
                if error is KeptCopy.Changed {
                    if try road.store.note(key) == owed { try road.store.setNote(key, nil) }
                } else { failed = true }
                await note("conversation files", error)
                continue
            }
            guard self.road === road else { return failed }
            guard try road.store.note(key) == owed else { continue }
            if ready != nil, var laid = try road.store.laid(parts[0])?.laid {
                laid.digest = ZoneStore.Laid.owed
                try road.store.noteLaid([laid], in: parts[1])
                changed(session: parts[1])
            }
            try road.store.setNote(key, nil)
        }
        return failed
    }

    func attach(_ whole: PersistedAttachment, to body: inout ZoneMessage, of name: String, _ road: Road) throws {
        guard let path = whole.path else { throw KeptCopy.Changed() }
        let (file, _) = try Self.file(whole, at: URL(fileURLWithPath: path))
        var files = body.files ?? []
        let index = files.firstIndex { $0.attachment == whole.id } ?? files.count
        if index == files.count { files.append(file) }
        body.files = files
        try owe(ZoneName.file(index, of: name), at: path, road)
    }

    func owe(_ file: String, at path: String, _ road: Road) throws {
        guard try road.store.laid(file) == nil else { return letGo(path) }
        try oweMissing(file, at: path, road)
    }

    func oweMissing(_ file: String, at path: String, _ road: Road) throws {
        let key = Self.owedFile + file
        if try road.store.note(key) != path { try road.store.setNote(key, path) }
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
                if error is KeptCopy.Changed { try clear(owed, road) }
                else { failed.insert(owed.name) }
                await note("conversation file \(owed.file.name.isEmpty ? owed.file.attachment : owed.file.name)", error)
            }
        }
        if self.road === road, try await makeSmaller(road) { return true }
        return !failed.isEmpty
    }

    private func nextFile(_ road: Road, besides failed: Set<String>) throws -> FileOwed? {
        let ranks = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        typealias Holder = (session: String?, files: [ZoneMessage.File]?)
        var holders: [String: Holder] = [:]
        func holder(_ message: String) throws -> Holder {
            if let known = holders[message] { return known }
            let laid = try road.store.laid(message)
            let found = (laid?.session, laid?.laid.extra?.files)
            holders[message] = found
            return found
        }
        var next: (rank: Int, owed: FileOwed)?
        for (key, path) in try road.store.notes(Self.owedFile) {
            let name = String(key.dropFirst(Self.owedFile.count))
            guard !failed.contains(name) else { continue }
            guard let (message, index) = ZoneName.holder(of: name), case let (session?, files?) = try holder(message),
                  files.indices.contains(index), !files[index].isVacant else {
                try road.store.setNote(key, nil)
                letGo(path)
                continue
            }
            let rank = ranks[session] ?? .max
            if let next, next.rank <= rank { continue }
            next = (rank, FileOwed(session: session, name: name, path: path, file: files[index]))
        }
        return next?.owed
    }

    private func current(_ owed: FileOwed, _ road: Road) throws -> Bool {
        guard let (message, index) = ZoneName.holder(of: owed.name), let holder = try road.store.laid(message),
              holder.session == owed.session, let files = holder.laid.extra?.files else { return false }
        return files.indices.contains(index) && files[index] == owed.file
    }

    private func clear(_ owed: FileOwed, _ road: Road) throws {
        let key = Self.owedFile + owed.name
        if try road.store.note(key) == owed.path, try current(owed, road) {
            try road.store.setNote(key, nil)
            letGo(owed.path)
        }
    }

    @concurrent private static func stage(_ owed: FileOwed, at snapshot: URL) async throws {
        let file = URL(fileURLWithPath: owed.path)
        if case .present(_, _, let size, _, _, _, _)? = SnapshotTailOpLog.fileStamp(file), size != owed.file.bytes {
            throw KeptCopy.Changed()
        }
        let (bytes, digest) = try KeptCopy.verified(file)
        guard bytes.count == owed.file.bytes, digest == owed.file.sha256 else { throw KeptCopy.Changed() }
        if file != snapshot { try bytes.write(to: snapshot, options: .withoutOverwriting) }
    }

    private func lay(_ owed: FileOwed, _ road: Road) async throws {
        let source = URL(fileURLWithPath: owed.path)
        let staged = source.deletingLastPathComponent().path == wholeWords.path
        let snapshot = staged ? source : FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { if !staged { try? FileManager.default.removeItem(at: snapshot) } }
        try await Self.stage(owed, at: snapshot)
        guard self.road === road, try current(owed, road) else { return }
        let thing = ZoneThing(name: owed.name, kind: .file, pen: .agent, session: owed.session, body: try ZoneThing.text(owed.file),
                              file: snapshot).sealed(with: road.secret)
        try await road.transport.saveZone([thing], in: road.zone)
        guard self.road === road else { throw ZoneFailure.missing }
        if try current(owed, road) {
            try road.store.noteLaid([.init(name: owed.name, digest: owed.file.sha256)], in: owed.session)
        } else {
            try await road.transport.saveZone([], removing: [owed.name], in: road.zone)
        }
        try clear(owed, road)
    }

    func clearUnusedUploads(_ road: Road) throws {
        guard live.isEmpty, dirty.isEmpty, FileManager.default.fileExists(atPath: wholeWords.path) else { return }
        let held = Set(try road.store.notes(Self.owedFile).map { URL(fileURLWithPath: $0.value).lastPathComponent })
        for file in try FileManager.default.contentsOfDirectory(at: wholeWords, includingPropertiesForKeys: [.isRegularFileKey])
            where file.pathExtension == "upload" && !held.contains(file.lastPathComponent) {
            let mark = file.deletingPathExtension().lastPathComponent
            guard mark.count == 64, mark.allSatisfy(\.isHexDigit),
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            try FileManager.default.removeItem(at: file)
        }
    }

    private func letGo(_ path: String) {
        guard URL(fileURLWithPath: path).deletingLastPathComponent().path == wholeWords.path else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    nonisolated var wholeWords: URL {
        ICloudSyncStatePaths.stateDirectory(dataRoot: sync.dataRoot).appendingPathComponent("whole", isDirectory: true)
    }
}
