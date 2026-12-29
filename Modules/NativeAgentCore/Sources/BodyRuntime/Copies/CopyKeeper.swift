import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CopyKeeper.swift` | What is being done with copies now: one being made, a life being made ready with how far it is, one that is ready, or why the last try failed; every door asks and reads here |

public actor CopyKeeper {
    public enum Step: Sendable {
        case preparing(at: Date)
        case ready(at: Date)
    }

    struct Reading: Sendable {
        let shelf: CopyShelf
        let latest: LifeCopy?
        let latestStanding: CopyStanding?
        let making: Bool
        let preparing: LifeCopy?
        let progress: GoingBack.Progress?
        let ready: NextLife?
        let trouble: String?
    }

    static let DidChange = Notification.Name("NativeAgentCopiesDidChange")

    let dataRoot: URL
    private var making = 0
    private var preparing: (copy: LifeCopy, task: Task<Void, Never>)?
    private var progress: GoingBack.Progress?
    private var trouble: String?
    private var asked: Set<URL> = []

    init(dataRoot: URL) { self.dataRoot = dataRoot }

    static func changed() { NotificationCenter.default.post(name: DidChange, object: nil) }

    func reading() async throws -> Reading {
        let root = dataRoot
        let read = try await VolumeIO.run(on: .copies) { () throws -> (CopyShelf, LifeCopy?, CopyStanding?, NextLife?) in
            let shelf = CopyShelf.read(root)
            let latest = shelf.mine.first { $0.form == .packed || $0.form == .folder }
            return (shelf, latest, latest.map { CopyShelf.standing(of: $0) }, try NextLife.ready(beside: root))
        }
        bringRecords(of: read.0)
        return Reading(shelf: read.0, latest: read.1, latestStanding: read.2, making: making > 0, preparing: preparing?.copy, progress: progress,
                       ready: read.3, trouble: trouble)
    }

    private func bringRecords(of shelf: CopyShelf) {
        let away = (shelf.mine + shelf.others.flatMap(\.copies)).filter(\.recordAway)
            .map { $0.url.appendingPathComponent(CopyReceipt.filename) }
            + shelf.others.filter { !$0.id.isEmpty && $0.mac == nil }.compactMap { folder in
                folder.copies.first.map { $0.place.folder.appendingPathComponent(CopyAbout.filename) }
            }
        let new = Set(away).subtracting(asked)
        guard !new.isEmpty else { return }
        asked.formUnion(new)
        for url in new {
            Task {
                do {
                    try await CloudFiles.bringDown(url)
                    Self.changed()
                } catch { nativeLog("[copies] a record did not come down from iCloud: %@", error.localizedDescription) }
            }
        }
    }

    public func make(reason: String) async throws -> (copy: LifeCopy, words: String) {
        making += 1
        trouble = nil
        Self.changed()
        defer {
            making -= 1
            Self.changed()
        }
        do {
            let copy = try await CopyMaker.make(reason: reason, root: dataRoot, serving: .asked)
            return (copy, words(for: copy))
        } catch let kept as CopyPublicationFailure {
            return (kept.copy, words(for: kept.copy) + " I couldn’t update the folder record. " + kept.cause)
        } catch {
            if !(error is CancellationError) { trouble = "I could not make a copy: " + error.localizedDescription }
            throw error
        }
    }

    private func words(for copy: LifeCopy) -> String {
        let left = copy.summary.map { $0.withheld == 0 ? "" : " \($0.withheld) \($0.withheld == 1 ? "file or folder was" : "files and folders were") left out; the copy says which and why." } ?? ""
        return (copy.place.cloud ? "A copy of me is in your iCloud Drive, in \(copy.place.folder.lastPathComponent). iCloud uploads it from here."
            : "I saved this copy on this Mac only. " + CopyWords.driveOff) + left
    }

    public func goBack(
        to id: String, arriving: Bool = false, whenReady: (@Sendable () async -> Void)? = nil
    ) async throws -> Step {
        let root = dataRoot
        let found = try await VolumeIO.run(on: .copies) { () throws -> (NextLife?, LifeCopy?, [LifeCopy], Bool) in
            let next = try NextLife.ready(beside: root)
            if var ready = next, ready.copy == id, ready.trouble != nil {
                let folder = NextLife.folder(beside: root)
                try LifeCrossing.removePartialCarry(in: folder, life: ready)
                try GoingBack.remaining(ready, root: root, staged: folder).room.check()
                ready.carrying = false
                ready.carriedSelections = nil
                ready.trouble = nil
                try ready.save(in: folder)
            }
            if next != nil { return (next, nil, [], false) }
            let shelf = CopyShelf.read(root)
            let copy = shelf.copy(id)
            let foreign = shelf.others.contains { !$0.id.isEmpty && $0.copies.contains { $0.url == copy?.url } }
            return (next, copy, shelf.mine + shelf.others.flatMap(\.copies), arriving || foreign)
        }
        if let ready = found.0 {
            guard ready.copy == id else {
                throw CopyFiles.error(409, "I am ready to go back to how I was \(CopyWords.moment(ready.at)). Restart me to finish that, or take it back first.")
            }
            return .ready(at: ready.at)
        }
        if let preparing {
            guard preparing.copy.id == id else {
                throw CopyFiles.error(409, "I am already getting ready to go back to how I was \(CopyWords.moment(preparing.copy.at)). Take that back first.")
            }
            return .preparing(at: preparing.copy.at)
        }
        guard let copy = found.1 else {
            if arriving { throw CopyFiles.error(404, "I can’t find that copy in iCloud Drive anymore. Check the folder in Finder and come back here.") }
            throw CopyMissing(id: id, offered: found.2)
        }
        trouble = nil
        progress = nil
        let (heard, said) = AsyncStream<GoingBack.Progress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task { [weak self] in
            let trouble: String?
            var ready = false
            do {
                _ = try await GoingBack.prepare(copy, root: root, arriving: found.3) { said.yield($0) }
                trouble = nil
                ready = true
            } catch is CancellationError { trouble = nil }
            catch {
                let words = arriving ? "I couldn’t bring that copy here. " : "I could not get ready to go back to how I was \(CopyWords.moment(copy.at)). "
                trouble = words + error.localizedDescription
            }
            said.finish()
            await self?.finished(trouble)
            if ready, !Task.isCancelled { await whenReady?() }
        }
        preparing = (copy, task)
        Task { [weak self] in
            for await progress in heard { await self?.moved(progress) }
        }
        Self.changed()
        return .preparing(at: copy.at)
    }

    private func moved(_ now: GoingBack.Progress) {
        guard preparing != nil else { return }
        progress = now
        Self.changed()
    }

    private func finished(_ words: String?) {
        preparing = nil
        progress = nil
        trouble = words
        Self.changed()
    }

    public func takeBack() async throws {
        if let task = preparing?.task {
            task.cancel()
            await task.value
        }
        trouble = nil
        let root = dataRoot
        defer { Self.changed() }
        try await VolumeIO.run(on: .archives) { try NextLife.discard(beside: root) }
    }
}

struct CopyMissing: LocalizedError {
    let id: String
    let offered: [LifeCopy]
    var errorDescription: String? { "No copy has id \(id.isEmpty ? "(none passed)" : id). Pass id, one of these." }
}
