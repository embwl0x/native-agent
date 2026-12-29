import Darwin
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CopyMaker.swift` | The one writer: makes a copy in this root's own folder, leans on the packs that already hold what has not changed, publishes it whole once its own reader accepts it and, for the monthly copy, once no user is waiting, and retires surplus monthly copies only behind three confirmed uploads |

struct CopyPublicationFailure: LocalizedError {
    let copy: LifeCopy
    let cause: String
    var errorDescription: String? {
        "The copy \(copy.id) was made and verified. I couldn’t update its folder record. \(cause)"
    }
}

enum CopyMaker {
    struct EmptyHistory: Error {}

    static let keepCount = 3
    static let monthApart: TimeInterval = 28 * 86_400

    static func make(reason: String, root: URL, serving: Serving, now: Date = Date()) async throws -> LifeCopy {
        UserWaiting.shared.need(.copies, serving: serving)
        defer { UserWaiting.shared.needMet(.copies, serving: serving) }
        try await UserWaiting.shared.giveWay(.copies, serving: serving)
        return try await DurableFiles.withFileLock(root.appendingPathComponent("backups/capture")) {
            try await makeLocked(reason: reason, root: root, serving: serving, now: now)
        }
    }

    @concurrent private static func makeLocked(reason: String, root: URL, serving: Serving, now: Date) async throws -> LifeCopy {
        if serving == .upkeep, try CopyPlace.conversations(in: root).isEmpty, try LifeCapture.countMemories(in: root) == 0 {
            throw EmptyHistory()
        }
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
        let held = try await leanable(in: place)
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
        let receipt = try seal(captured.manifest, memories: captured.memories, stage: stage, into: publication, snapshot: snapshot, capturedAt: capturedAt, byItself: serving == .upkeep)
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
            guard place.cloud else { return nil }
            do {
                try sign(copy, root: root)
                return nil
            } catch { return error.localizedDescription }
        }
        if let trouble { throw CopyPublicationFailure(copy: copy, cause: trouble) }
        return copy
    }

    private static func seal(
        _ manifest: CopyManifest, memories: Int?, stage: URL, into publication: URL, snapshot: String, capturedAt: String, byItself: Bool
    ) throws -> CopyReceipt {
        let summary = CopySummary(manifest: manifest, memories: memories)
        if byItself && summary.emptyHistory { throw EmptyHistory() }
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
            daily: byItself, summary: summary, ancestry: manifest.ancestry)
        let url = publication.appendingPathComponent(CopyReceipt.filename)
        try CopyFiles.writeEncoded(receipt, to: url)
        guard let saved = try CopyFiles.smallFile(url, limit: CopyReceipt.byteLimit),
              try JSONDecoder().decode(CopyReceipt.self, from: saved) == receipt else {
            throw CopyFiles.error(500, "The copy's record could not be verified.")
        }
        return receipt
    }

    private static func leanable(in place: CopyPlace) async throws -> [String: CopyRow] {
        let archive = { @Sendable (copy: LifeCopy) in copy.url.appendingPathComponent(CopyReceipt.archiveName) }
        let (whole, newest) = try await VolumeIO.run(on: .archives) { () throws -> ([LifeCopy], LifeCopy?) in
            let whole = try CopyShelf.copies(in: place).filter { $0.form == .packed && $0.receipt != nil && $0.trouble == nil }
            let sound = whole.lazy.filter { CopyShelf.standing(of: $0, checking: true).isSound }
            return (whole, try sound.first { try CloudFiles.isHere(archive($0)) } ?? sound.first)
        }
        guard let newest else { return [:] }
        try await CloudFiles.bringDown(archive(newest))
        return try await VolumeIO.run(on: .archives) {
            let own = newest.url.lastPathComponent
            let files = try newest.checkedManifest().files.lazy.filter { $0.path != "memory/profile.json" }
            var current: [String: Int64] = [:]
            for row in files { current[row.pack ?? own, default: 0] += row.sizeBytes }
            let leaned = try Set(whole.compactMap { copy -> String? in
                guard let receipt = copy.receipt, current[copy.id, default: 0] >= receipt.sizeBytes,
                      try CopyShelf.isVerified(archive(copy), receipt: receipt, checking: true) == true else { return nil }
                return copy.id
            })
            var held: [String: CopyRow] = [:]
            for var row in files where leaned.contains(row.pack ?? own) {
                row.pack = row.pack ?? own
                held[row.path] = row
            }
            return held
        }
    }

    private static func sign(_ copy: LifeCopy, root: URL) throws {
        guard let home = try CopyHome.read(root), home.folder == copy.place.folder.lastPathComponent else {
            throw CopyFiles.error(409, "I can’t confirm whose folder this is.")
        }
        let url = copy.place.folder.appendingPathComponent(CopyAbout.filename)
        if try CopyFiles.exists(url) {
            guard try CloudFiles.isHere(url) else {
                CloudFiles.ask(for: url)
                throw CopyFiles.error(409, "iCloud hasn’t brought down the record of whose folder this is.")
            }
            do {
                guard let current = try CopyAbout.read(copy.place.folder), current.id == home.id else {
                    throw CopyFiles.error(409, "I can’t replace the record of whose folder this is.")
                }
                if current.lastCopy == copy.id { return }
            } catch is DecodingError { nativeLog("[copies] the record of whose folder this is could not be read; I am writing it again.") }
        }
        try CopyFiles.writeEncoded(CopyAbout(id: home.id, agent: copy.summary?.agent, mac: copy.summary?.mac, lastCopy: copy.id,
            lastCopyAt: NativeTimestampFormat.fractionalZulu(copy.at), version: copy.summary?.version), to: url)
    }

    enum Check: Sendable {
        case pending(String)
        case retirementFailed(String)
    }

    static func reconcile(root: URL) async throws -> Check? {
        guard CopyPlace.driveIsOn(), let place = try CopyPlace.own(root) else { return nil }
        try await UserWaiting.shared.giveWay(.copies, serving: .upkeep)
        return try await settle { try await DurableFiles.withFileLock(root.appendingPathComponent("backups/capture")) {
            try await VolumeIO.run(on: .archives) { () throws -> Check? in
                let packed = try CopyShelf.copies(in: place).filter { $0.form == .packed }
                guard let latest = packed.first else { return nil }
                if latest.receipt != nil { try sign(latest, root: root) }
                let automatic = packed.filter { $0.receipt?.isByItself == true }
                if let copy = automatic.first, case .sending = CopyShelf.standing(of: copy).reading {
                    let checked = CopyShelf.standing(of: copy, checking: true)
                    if checked.isSound {
                        for file in checked.failures.keys where latest.receipt != nil || file.lastPathComponent != CopyAbout.filename {
                            try CloudFiles.republish(file)
                        }
                        return .pending("\(copy.id) " + checked.words)
                    }
                }
                do { try retire(packed, automatic: automatic) }
                catch { return .retirementFailed(error.localizedDescription) }
                return nil
            }
        } }
    }

    private static func retire(_ packed: [LifeCopy], automatic: [LifeCopy]) throws {
        guard !packed.contains(where: \.recordAway) else { return }
        if let unread = packed.first(where: { $0.receipt == nil }) {
            throw CopyFiles.error(409, "I kept older copies because I couldn’t read the record for \(unread.id).")
        }
        var months: [LifeCopy] = []
        for copy in automatic where months.last.map({ $0.at.timeIntervalSince(copy.at) >= monthApart }) ?? true { months.append(copy) }
        guard months.count >= keepCount, let oldest = months.prefix(keepCount).last else { return }
        let older = automatic.filter { $0.at < oldest.at }
        let required = Set(packed.lazy.filter { copy in !older.contains { $0.id == copy.id } }.flatMap { $0.receipt?.packs ?? [] })
        guard older.contains(where: { !required.contains($0.id) }),
              months.prefix(keepCount).allSatisfy({ CopyShelf.standing(of: $0, checking: true).reading == .inCloud }) else { return }
        var surplus = Set(older.map(\.id))
        var foreign: [String] = []
        for copy in packed where surplus.contains(copy.id) {
            let contents = try FileManager.default.contentsOfDirectory(atPath: copy.url.path)
            if Set(contents).subtracting([".DS_Store"]) != [CopyReceipt.archiveName, CopyReceipt.filename] {
                surplus.remove(copy.id)
                foreign.append(copy.id)
            }
        }
        var pending = packed.filter { !surplus.contains($0.id) }
        let byID = Dictionary(uniqueKeysWithValues: packed.map { ($0.id, $0) })
        while let copy = pending.popLast() {
            for name in copy.receipt?.packs ?? [] where surplus.remove(name) != nil {
                if let pack = byID[name] { pending.append(pack) }
            }
        }
        for copy in packed where surplus.contains(copy.id) {
            guard try CopyShelf.receipt(in: copy.url) == copy.receipt,
                  CopyShelf.standing(of: copy, checking: true).reading == .inCloud else { return }
            for name in [CopyReceipt.archiveName, CopyReceipt.filename, ".DS_Store"] {
                let url = copy.url.appendingPathComponent(name)
                if unsafe unlink(url.path) != 0, errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            guard unsafe rmdir(copy.url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        guard foreign.isEmpty else {
            throw CopyFiles.error(409, "Older copies hold files NativeAgent did not write: " + foreign.prefix(3).joined(separator: ", "))
        }
    }
}
