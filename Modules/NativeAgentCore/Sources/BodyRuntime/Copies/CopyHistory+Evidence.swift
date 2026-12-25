import DeskCore
import Foundation
import MindCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CopyHistory+Evidence.swift` | Finds verified continuations across copy folders and brings forward only forgets and the clock's answers to declarations the chosen life already had, only for stores the copy replaces |

extension CopyShelf {
    func dates(for copy: LifeCopy, local: CopyHistory?) -> String {
        let partial = copy.form == .point
        if let scopes = copy.covers, !CopyWords.includesMemory(scopes), !CopyLaw.isCovered(CopyHistory.clock, by: scopes) { return "" }
        let own = copy.ancestry == nil && mine.contains { $0.url == copy.url }
        let ancestry = copy.ancestry ?? (own ? local : CopyHistory.origin(life: nil, snapshot: CopyHistory.identity(copy.receipt?.snapshot)))
        if own, ancestry == nil, !partial || copy.lifeID == runningLife { return "" }
        let sources = continuations(of: ancestry, at: copy.at, pointLife: partial ? copy.lifeID : nil, local: local)
        let now = sources.history?.history == local?.history ? local?.branch : nil
        var dates: [String: Date] = [:]
        var unavailable = false
        for candidate in sources.copies {
            if let now, candidate.ancestry?.branch == now { continue }
            let branch = candidate.evidenceKey
            guard dates[branch] == nil else { continue }
            let standing = CopyShelf.standing(of: candidate)
            guard standing.isSound, !partial || standing.onDisk else {
                unavailable = true
                continue
            }
            dates[branch] = candidate.at
        }
        if partial, unavailable {
            guard let through = dates.values.max() else { return "I can’t check every later request to forget or completed task on this Mac." }
            return CopyWords.reach(copy.at, through: through, earliest: dates.values.min()) + " I can’t check every copy on this Mac."
        }
        if now != nil, dates.isEmpty { return "" }
        return CopyWords.reach(copy.at, through: now == nil ? dates.values.max() : Date(), earliest: dates.values.min())
    }

    fileprivate func continuations(of ancestry: CopyHistory?, at date: Date, pointLife: String?, local: CopyHistory?) -> (history: CopyHistory?, copies: [LifeCopy]) {
        var chosen = ancestry
        if let pointLife {
            if pointLife == runningLife {
                chosen = local
            } else if let earlier = mine.first(where: { $0.form == .earlier && $0.lifeID == pointLife }) {
                guard let history = earlier.ancestry else { return (nil, [earlier]) }
                chosen = history
            } else {
                chosen = CopyHistory.origin(life: CopyHistory.identity(pointLife), snapshot: nil)
            }
        }
        guard let chosen else { return (nil, []) }
        let copies = (mine + others.flatMap(\.copies)).filter { copy in
            guard let source = copy.ancestry, source.history == chosen.history, copy.trouble == nil else { return false }
            return source.branch != chosen.branch || copy.at > date
        }.sorted { $0.at > $1.at }
        return (chosen, copies)
    }
}

private extension NextLife {
    mutating func missed(_ copy: LifeCopy) {
        guard covers != nil else { return }
        let branch = copy.evidenceKey
        if let date = uncheckedBranches?[branch], date >= copy.at { return }
        if uncheckedBranches == nil { uncheckedBranches = [:] }
        uncheckedBranches?[branch] = copy.at
    }
}

extension LifeCopy {
    fileprivate var evidenceKey: String { ancestry?.branch.uuidString ?? id }

    var archives: [URL] {
        parts.map { place.folder.appendingPathComponent($0).appendingPathComponent(CopyReceipt.archiveName) }
    }

    func checkedManifest() throws -> CopyManifest {
        guard let receipt else { return try CopyShelf.manifest(in: url) }
        let manifest = try CopyArchive.manifest(in: url.appendingPathComponent(CopyReceipt.archiveName), receipt: receipt)
        if manifest.ancestry != nil || receipt.ancestry != nil {
            guard receipt.ancestry == manifest.ancestry, receipt.snapshot == manifest.id,
                  receipt.capturedAt == manifest.createdAt, let captured = NativeTimestampFormat.parseISO8601FractionalFirst(manifest.createdAt),
                  CopyPlace.folderName(at: captured) == url.lastPathComponent,
                  let ancestry, ancestry.history.uuidString != DataRootLife.first, ancestry.branch.uuidString != DataRootLife.first,
                  Set(receipt.packs ?? []) == Set(manifest.files.compactMap(\.pack)) else {
                throw CopyFiles.error(422, "The history of this copy doesn't match its record.")
            }
        }
        return manifest
    }
}

extension CopyHistory {
    static let clock = "clock/times.json"

    static func complete(in root: URL) throws -> CopyHistory? {
        guard try CopyFiles.exists(root.appendingNativeRelativePath(MemoryStorage.databaseRelativePath)),
              try CopyFiles.exists(OneClock.savedTimesURL(dataRoot: root)) else { return nil }
        return try read(in: root)
    }

    static func local(in root: URL, for life: NextLife) throws -> CopyHistory? {
        guard let ancestry = life.ancestry,
              let present = try read(in: root), present.history == ancestry.history else { return nil }
        return present
    }

    private static func declarations(in next: URL) async throws -> [String: String] {
        var stamps: [String: String] = [:]
        let items = try await DeskStore(dataRoot: next).copiedItems()
        for item in items where MyQueue.carries(item) && item.step?.statusIsUnreadable != true {
            stamps[MyQueueReady.time(item.handle)] = MyQueueReady.stamp(item)
            if let entry = MyQueue.causalEntry(item), let time = MyQueue.timeDeclaration(for: entry) {
                stamps[time.id] = time.declarationStamp
            }
        }
        return stamps
    }

    private static func apply(from source: URL, to next: URL, at date: Date, branch: String,
                              desk: [String: String], life: inout NextLife) throws {
        try LifeCrossing.requireStores(in: source)
        let memory = source.appendingNativeRelativePath(MemoryStorage.databaseRelativePath)
        let times = OneClock.savedTimesURL(dataRoot: source)
        var missing: [String] = []
        if life.covering(MemoryStorage.databaseRelativePath) {
            if try CopyFiles.exists(memory) {
                try CopyFiles.requireFile(memory)
                let path = next.appendingNativeRelativePath(MemoryStorage.databaseRelativePath)
                try CopyFiles.requireFile(path)
                try MemoryStorage.keepForgotten(MemoryStorage.forgotten(at: memory), in: path)
            } else { missing.append("what you asked me to forget") }
        }
        if life.covering(clock) {
            if try CopyFiles.exists(times) {
                try CopyFiles.requireFile(times)
                let path = OneClock.savedTimesURL(dataRoot: next)
                let original = try OneClock.readSavedTimes(at: path)
                let current = try OneClock.readSavedTimes(at: times)
                if let kept = try ClockRestoreFence.prepare(current: current, original: original, desk: desk) {
                    try DurableFiles.writeDataAtomicDurable(kept, to: path)
                }
            } else { missing.append("which scheduled tasks were settled") }
        }
        if missing.isEmpty {
            life.checkedThrough = max(life.checkedThrough ?? date, date)
            if life.checkedBranches == nil { life.checkedBranches = [:] }
            life.checkedBranches?[branch] = date
            if let missed = life.uncheckedBranches?[branch], missed <= date { life.uncheckedBranches?[branch] = nil }
        } else {
            let note = "I couldn't check " + missing.joined(separator: " or ") + " through " + CopyWords.moment(date) + "."
            if !life.notes.contains(note) { life.notes.append(note) }
        }
    }

    static func carryLater(into next: URL, beside root: URL, life: NextLife, downloading: Bool) async throws -> NextLife {
        guard life.covering(MemoryStorage.databaseRelativePath) || life.covering(clock) else { return life }
        var result = life
        guard life.covers != nil || life.ancestry != nil else { return result }
        var shelf = CopyShelf.read(root)
        let bringDown = downloading && life.covers == nil
        if bringDown {
            let away = (shelf.mine + shelf.others.flatMap(\.copies)).filter { $0.recordAway }
            for copy in away {
                do { try await CrossingPlan.bringDown(copy.url.appendingPathComponent(CopyReceipt.filename)) }
                catch let error as NSError where error.domain == "NativeAgentCopy" && error.code == 503 {
                    result.notes.append("I couldn't check the copy from " + CopyWords.moment(copy.at) + ". " + error.localizedDescription)
                }
            }
            if !away.isEmpty { shelf = CopyShelf.read(root) }
        }
        if !shelf.troubles.isEmpty {
            let note = "I couldn’t read every folder to check later requests to forget and completed tasks."
            if !result.notes.contains(note) { result.notes.append(note) }
        }
        let partial = life.covers != nil
        if partial, result.pointLife == nil {
            result.pointLife = shelf.mine.first { $0.form == .point && $0.id == life.copy }?.lifeID
        }
        let present = try complete(in: root)
        let running = try partial && result.pointLife == shelf.runningLife ? start(in: root) : present
        let sources = shelf.continuations(of: life.ancestry, at: life.at, pointLife: result.pointLife, local: running)
        result.ancestry = sources.history
        let liveBranch = present?.history == sources.history?.history ? present?.branch : nil
        let local = try downloading ? nil : Self.local(in: root, for: result)
        guard !sources.copies.isEmpty || local != nil else {
            if partial, !downloading, result.checkedThrough == nil, result.uncheckedBranches == nil, result.notes.isEmpty {
                result.notes.append("I couldn’t check later requests to forget or completed tasks for this restore point.")
            }
            return result
        }
        let desk: [String: String] = life.covering(clock) ? try await declarations(in: next) : [:]
        for copy in sources.copies {
            if let liveBranch, copy.ancestry?.branch == liveBranch { continue }
            let branch = copy.evidenceKey
            if let checked = result.checkedBranches?[branch], checked >= copy.at { continue }
            if copy.form == .earlier {
                guard try read(in: copy.url) == copy.ancestry, try lifeID(in: copy.url) == copy.lifeID else {
                    result.missed(copy)
                    continue
                }
                try applyRoot(copy.url, to: next, at: copy.at, branch: branch, desk: desk, life: &result)
            } else if copy.form == .packed {
                do {
                    guard try await verified(copy, downloading: bringDown) else {
                        result.missed(copy)
                        continue
                    }
                } catch let error as NSError where error.domain == "NativeAgentCopy" && error.code == 503 {
                    result.notes.append("I couldn't check the copy from " + CopyWords.moment(copy.at) + ". " + error.localizedDescription)
                    continue
                }
                try applyVerified(copy, to: next, branch: branch, desk: desk, life: &result)
            }
        }
        if let local {
            try applyRoot(root, to: next, at: Date(), branch: local.branch.uuidString, desk: desk, life: &result)
        }
        return result
    }

    private static func applyRoot(_ source: URL, to next: URL, at date: Date, branch: String,
                                  desk: [String: String], life: inout NextLife) throws {
        var room = CrossingPlan()
        try room.reserve(CrossingPlan.changes(in: source), at: next)
        try room.reserve(CrossingPlan.changes(in: next), at: next)
        try room.check()
        do { try apply(from: source, to: next, at: date, branch: branch, desk: desk, life: &life) }
        catch { throw room.failure(error) }
    }

    private static func verified(_ copy: LifeCopy, downloading: Bool) async throws -> Bool {
        if downloading {
            let candidate = try await GoingBack.withRecords(copy)
            guard candidate.receipt == copy.receipt, CopyShelf.standing(of: candidate).isSound else { return false }
            var downloads = CrossingPlan()
            for url in candidate.archives { downloads.download(url) }
            try downloads.check()
            for url in candidate.archives { try await CrossingPlan.bringDown(url) }
        }
        return CopyShelf.standing(of: copy, checking: true).verified
    }

    private static func applyVerified(_ copy: LifeCopy, to next: URL, branch: String, desk: [String: String], life: inout NextLife) throws {
        let manifest = try copy.checkedManifest()
        let rows = manifest.files.filter { ($0.path == MemoryStorage.databaseRelativePath || $0.path == clock) && life.covering($0.path) }
        let bytes = rows.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let temporary = FileManager.default.temporaryDirectory
        let scratch = temporary.appendingPathComponent("NativeAgent-evidence-\(UUID().uuidString)", isDirectory: true)
        var room = CrossingPlan()
        try room.reserve(bytes, at: temporary)
        try room.reserve(bytes, at: next)
        try room.reserve(CrossingPlan.changes(in: next), at: next)
        try room.check()
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: scratch) }
            for (name, wanted) in Dictionary(grouping: rows, by: { $0.pack ?? copy.url.lastPathComponent }) {
                let archive = copy.place.folder.appendingPathComponent(name).appendingPathComponent(CopyReceipt.archiveName)
                try CopyArchive.unpack(archive, rows: wanted, into: scratch) { _ in }
            }
            try apply(from: scratch, to: next, at: copy.at, branch: branch, desk: desk, life: &life)
        } catch { throw room.failure(error) }
    }
}
