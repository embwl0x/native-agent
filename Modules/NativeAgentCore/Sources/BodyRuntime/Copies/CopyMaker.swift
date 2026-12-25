import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CopyMaker.swift` | The one writer: makes a copy in this root's own folder, leans on the packs that already hold what has not changed, publishes it whole once its own reader accepts it and, for a daily copy, once no user is waiting, and retires only an older daily copy no other copy names |

struct CopyRetentionFailure: LocalizedError {
    let copy: LifeCopy
    let cause: String
    var errorDescription: String? {
        "The copy \(copy.id) was made and verified; tidying the folder after it failed: \(cause)"
    }
}

enum CopyMaker {
    static let keepCount = 14

    static func make(reason: String, root: URL, serving: Serving, now: Date = Date()) async throws -> LifeCopy {
        UserWaiting.shared.need(.copies, serving: serving)
        defer { UserWaiting.shared.needMet(.copies, serving: serving) }
        try await UserWaiting.shared.giveWay(.copies, serving: serving)
        return try await DurableFiles.withFileLock(root.appendingPathComponent("backups/capture")) {
            try await makeLocked(reason: reason, root: root, serving: serving, now: now)
        }
    }

    @concurrent private static func makeLocked(reason: String, root: URL, serving: Serving, now: Date) async throws -> LifeCopy {
        let place = try await VolumeIO.run(on: .archives) { () throws -> CopyPlace in
            if CopyPlace.driveIsOn() {
                let own = try CopyPlace.openOwn(root)
                try CopyPlace.adoptEarlierCopies(into: own, root: root)
                return own
            }
            guard serving != .upkeep else { throw CopyFiles.error(503, CopyWords.driveOff) }
            let here = CopyPlace.onThisMac(root)
            try FileManager.default.createDirectory(at: here.folder, withIntermediateDirectories: true)
            return here
        }
        let ancestry = try CopyHistory.start(in: root)
        let held = try await VolumeIO.run(on: .archives) { try leanable(in: place) }
        let capturedAt = NativeTimestampFormat.fractionalZulu(now)
        guard let at = NativeTimestampFormat.parseISO8601FractionalFirst(capturedAt) else { throw CopyFiles.error(500, "The copy's time is invalid.") }
        let name = CopyPlace.folderName(at: at)
        let identity = UUID()
        let snapshot = identity.uuidString.lowercased()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("NativeAgent-copy-\(snapshot)", isDirectory: true)
        let stage = work.appendingPathComponent("stage", isDirectory: true)
        let publication = work.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var publishing = false
        defer { if !publishing { try? FileManager.default.removeItem(at: work) } }
        var captured = try await LifeCapture(root: root, stage: stage, held: held).capture(id: snapshot, reason: reason, createdAt: capturedAt)
        captured.manifest.ancestry = ancestry
        try await UserWaiting.shared.giveWay(.copies, serving: serving)
        try FileManager.default.createDirectory(at: publication, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let receipt = try seal(captured.manifest, memories: captured.memories, stage: stage, into: publication, snapshot: snapshot, capturedAt: capturedAt, daily: serving == .upkeep)
        try await UserWaiting.shared.giveWay(.copies, serving: serving)
        try Task.checkCancellation()
        publishing = true
        let destination = place.folder.appendingPathComponent(name, isDirectory: true)
        let copy = LifeCopy(id: name, at: at, form: .packed, place: place, url: destination, receipt: receipt, summary: receipt.summary)
        let trouble = try await settle { () async throws -> String? in
            try await VolumeIO.run(on: .archives, onFinish: {
                do { try FileManager.default.removeItem(at: work) }
                catch { nativeLog("[copies] staging cleanup unavailable: %@", error.localizedDescription) }
            }) {
                try CopyFiles.requireFolder(place.folder)
                try FileManager.default.moveItem(at: publication, to: destination)
                try ancestry.following(identity).save(in: root)
                try CopyShelf.noteChecked(destination.appendingPathComponent(CopyReceipt.archiveName), receipt: receipt)
            }
            do {
                try await VolumeIO.run(on: .archives) {
                    if place.cloud { try sign(copy, root: root) }
                    try retire(in: place, committed: name)
                }
                return nil
            } catch { return error.localizedDescription }
        }
        if let trouble { throw CopyRetentionFailure(copy: copy, cause: trouble) }
        return copy
    }

    private static func seal(
        _ manifest: CopyManifest, memories: Int?, stage: URL, into publication: URL, snapshot: String, capturedAt: String, daily: Bool
    ) throws -> CopyReceipt {
        let data = stage.appendingPathComponent("data", isDirectory: true)
        let memory = data.appendingNativeRelativePath(MemoryStorage.databaseRelativePath)
        let identity = try CopyArchive.identity(in: data, parts: MemoryStorage.selfInBackup(at: memory))
        if manifest.files.first(where: { $0.path == MemoryStorage.databaseRelativePath })?.pack != nil {
            try FileManager.default.removeItem(at: memory)
        }
        let bytes = try manifest.encoded()
        guard bytes.count <= CopyManifest.byteLimit else {
            throw CopyFiles.error(413, "The copy's list of files is over \(CopyManifest.byteLimit) bytes. No copy was made.")
        }
        _ = try CopyManifest.decode(bytes)
        let archive = publication.appendingPathComponent(CopyReceipt.archiveName)
        try CopyArchive.pack(manifest: bytes, stage: stage, to: archive)
        try Task.checkCancellation()
        try CopyArchive.verify(archive, rows: manifest.files.filter { $0.pack == nil })
        let digest = try CopyFiles.digest(archive)
        let receipt = CopyReceipt(snapshot: snapshot, capturedAt: capturedAt, manifestSHA256: SHA256Hex.of(bytes), identitySHA256: identity,
            archiveSHA256: digest.sha256, sizeBytes: digest.sizeBytes, packs: Set(manifest.files.compactMap(\.pack)).sorted(),
            daily: daily, summary: CopySummary(manifest: manifest, memories: memories), ancestry: manifest.ancestry)
        let url = publication.appendingPathComponent(CopyReceipt.filename)
        try CopyFiles.writeEncoded(receipt, to: url)
        guard let saved = try CopyFiles.smallFile(url, limit: CopyReceipt.byteLimit),
              try JSONDecoder().decode(CopyReceipt.self, from: saved) == receipt else {
            throw CopyFiles.error(500, "The copy's record could not be verified.")
        }
        return receipt
    }

    private static func leanable(in place: CopyPlace) throws -> [String: CopyRow] {
        let whole = try CopyShelf.copies(in: place).filter { $0.form == .packed && $0.receipt != nil && $0.trouble == nil }
        let sound = whole.lazy.filter { CopyShelf.standing(of: $0, checking: true).isSound }
        let archive = { (copy: LifeCopy) in copy.url.appendingPathComponent(CopyReceipt.archiveName) }
        guard let newest = try sound.first(where: { try CloudFiles.isHere(archive($0)) }) else {
            guard let away = sound.first else { return [:] }
            CloudFiles.ask(for: archive(away))
            throw CopyFiles.error(503, "My last copy is in iCloud and not on this Mac, so I cannot tell what has changed since. I asked iCloud for it.")
        }
        let own = newest.url.lastPathComponent
        let files = try newest.checkedManifest().files.lazy.filter { $0.path != "memory/profile.json" }
        var current: [String: Int64] = [:]
        for row in files { current[row.pack ?? own, default: 0] += row.sizeBytes }
        let recent = Set(whole.prefix(keepCount - 1).map(\.id))
        let leaned = try Set(whole.compactMap { copy -> String? in
            guard let size = current[copy.id], let receipt = copy.receipt,
                  recent.contains(copy.id) || size >= receipt.sizeBytes,
                  try CopyShelf.isVerified(archive(copy), receipt: receipt, checking: false) == true else { return nil }
            return copy.id
        })
        var held: [String: CopyRow] = [:]
        for var row in files where leaned.contains(row.pack ?? own) {
            row.pack = row.pack ?? own
            held[row.path] = row
        }
        return held
    }

    private static func sign(_ copy: LifeCopy, root: URL) throws {
        guard let home = try CopyHome.read(root) else { return }
        try CopyFiles.writeEncoded(CopyAbout(id: home.id, agent: copy.summary?.agent, mac: copy.summary?.mac, lastCopy: copy.id,
            lastCopyAt: NativeTimestampFormat.fractionalZulu(copy.at), version: copy.summary?.version),
            to: copy.place.folder.appendingPathComponent(CopyAbout.filename))
    }

    private static func retire(in place: CopyPlace, committed: String) throws {
        let packed = try CopyShelf.copies(in: place).filter { $0.form == .packed }
        guard packed.first?.id == committed else { return }
        let older = packed.filter { $0.receipt?.isDaily == true }.dropFirst(keepCount)
        guard !older.isEmpty, !packed.contains(where: \.recordAway) else { return }
        if let unread = packed.first(where: { $0.receipt == nil }) {
            throw CopyFiles.error(409, "No older copy was retired, because what \(unread.id) needs is not known: \(unread.trouble ?? "it has no record").")
        }
        let needed = Set(packed.flatMap { $0.receipt?.packs ?? [] })
        let surplus = older.reversed().filter { !needed.contains($0.id) }
        guard !surplus.isEmpty else { return }
        guard let oldest = try surplus.first(where: {
            let contents = try FileManager.default.contentsOfDirectory(atPath: $0.url.path)
            return Set(contents).subtracting([".DS_Store"]) == [CopyReceipt.archiveName, CopyReceipt.filename]
        }) else {
            throw CopyFiles.error(409, "Older copies hold files NativeAgent did not write: " + surplus.prefix(3).map(\.id).joined(separator: ", "))
        }
        try FileManager.default.removeItem(at: oldest.url)
    }
}
