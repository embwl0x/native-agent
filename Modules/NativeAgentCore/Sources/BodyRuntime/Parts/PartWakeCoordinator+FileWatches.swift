import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `PartWakeCoordinator+FileWatches.swift` | Arm, confirm and release file watches for parts and the queue; a watch that is not attached says why and since when until it is |

extension PartWakeCoordinator {
    enum FileWatchDeclaration: Sendable { case queue, part(String) }

    static func withFileWatches<T>(_ signals: [String], dataRoot: URL, declaration: FileWatchDeclaration,
        isolation: isolated (any Actor)? = #isolation, isDeclared: (T) -> Bool = { _ in true },
        commit: () async throws -> T) async throws -> (T, Result<[JSONValue], SenseFailure>) {
        let paths = Set(signals.filter { $0.hasPrefix("file.changed:") }.map { indexedSignal($0, dataRoot: dataRoot) }).sorted()
        guard !paths.isEmpty else { return (try await commit(), .success([])) }
        let reserved = try await shared.reserveFileWatches(paths, dataRoot: dataRoot)
        let result: Result<T, Error>
        var attempted = false
        var confirm = false
        do {
            try await shared.waitForFileWatches(reserved)
            try Task.checkCancellation()
            attempted = true
            let committed = try await commit()
            confirm = isDeclared(committed)
            result = .success(committed)
        } catch { result = .failure(error) }
        let watches = await settle { [attempted, confirm] in
            await shared.releaseFileWatches(reserved, dataRoot: dataRoot, declaration: attempted ? declaration : nil, confirm: confirm)
        }
        return (try result.get(), watches)
    }

    static func fileWatchReceipt(_ watches: Result<[JSONValue], SenseFailure>, in receipt: [String: JSONValue]) -> [String: JSONValue] {
        switch watches {
        case .success(let readings):
            guard !readings.isEmpty else { return receipt }
            return receipt.merging(["file_watches": .array(readings)]) { $1 }
        case .failure(let failure):
            return failure.failureEvidence().merging(["effects": receipt["effects"] == .string("none") ? .string("none") : .string("partial"),
                "detail": .string(failure.message + " See the saved declaration in the result."),
                "result": .object(receipt)]) { $1 }
        }
    }

    private func reserveFileWatches(_ signals: [String], dataRoot: URL) throws -> [String: ScopedWaiter] {
        guard let epoch = lifecycle else {
            throw SenseSourceChange.fileWatchRefusal(at: Self.watchedURL(signals[0], dataRoot: dataRoot).path,
                cause: SenseFailure(code: "source_unavailable", message: "The file watch service is stopped."))
        }
        var reserved: [String: ScopedWaiter] = [:]
        for signal in signals {
            if watches[signal] == nil { startFileWatch(signal, dataRoot: dataRoot, epoch: epoch) }
            watches[signal]?.reservations += 1
            reserved[signal] = watches[signal]?.ready
        }
        return reserved
    }

    private func waitForFileWatches(_ reserved: [String: ScopedWaiter]) async throws {
        let ordered = reserved.sorted { $0.key < $1.key }
        for (signal, ready) in ordered {
            await ready.park()
            try Task.checkCancellation()
            _ = try fileWatchReading(signal, ready)
        }
        for (signal, ready) in ordered { _ = try fileWatchReading(signal, ready) }
    }

    private func fileWatchReading(_ signal: String, _ ready: ScopedWaiter) throws(SenseFailure) -> JSONValue {
        let path = String(signal.dropFirst("file.changed:".count))
        guard let watch = watches[signal], watch.ready === ready, let reading = watch.reading else {
            throw SenseSourceChange.fileWatchRefusal(at: path, cause: .init(code: "source_unavailable", message: "The file observation ended."))
        }
        switch reading {
        case .success(let reading):
            guard !watch.ended, reading.events.isArmed else {
                let detail = reading.events.armingFailure?.localizedDescription ?? "The file observation ended."
                throw SenseSourceChange.fileWatchRefusal(at: path, cause: .init(code: "source_unavailable", message: detail))
            }
            return reading.evidence
        case .failure(let cause): throw SenseSourceChange.fileWatchRefusal(at: path, cause: cause)
        }
    }

    private func releaseFileWatches(_ reserved: [String: ScopedWaiter], dataRoot: URL, declaration: FileWatchDeclaration?,
                                    confirm: Bool) async -> Result<[JSONValue], SenseFailure> {
        var refreshFailure: String?
        if let declaration, let epoch = lifecycle, reserved.contains(where: { watches[$0.key]?.ready === $0.value }) {
            switch declaration {
            case .queue:
                if case .failure(let error) = await refreshIntentions(dataRoot: dataRoot, epoch: epoch) {
                    refreshFailure = "The Desk could not be read. " + error.localizedDescription
                }
            case .part:
                refreshFailure = await refresh(dataRoot: dataRoot, epoch: epoch)
            }
        }
        let wanted = wantedFileWatches
        defer {
            for (signal, ready) in reserved {
                guard var watch = watches[signal], watch.ready === ready, watch.reservations > 0 else { continue }
                watch.reservations -= 1
                if watch.reservations == 0, watch.ended || !wanted.contains(signal) {
                    retireWatch(watches.removeValue(forKey: signal)?.task)
                } else {
                    watches[signal] = watch
                }
            }
        }
        guard confirm, let declaration else { return .success([]) }
        var readings: [JSONValue] = []
        for (signal, ready) in reserved.sorted(by: { $0.key < $1.key }) {
            let adopted = switch declaration {
            case .queue: intentionFiles.contains(signal)
            case .part(let id): index?[signal]?.contains(where: { $0.id == id }) == true
            }
            guard lifecycle != nil, refreshFailure == nil, adopted else {
                let detail = refreshFailure ?? "The saved declaration has no active subscription."
                return .failure(SenseSourceChange.fileWatchRefusal(at: String(signal.dropFirst("file.changed:".count)),
                    cause: .init(code: "source_unavailable", message: detail)))
            }
            do throws(SenseFailure) { readings.append(try fileWatchReading(signal, ready)) }
            catch { return .failure(error) }
        }
        return .success(readings)
    }

    private var wantedFileWatches: Set<String> {
        Set((index ?? [:]).keys.filter { $0.hasPrefix("file.changed:") }).union(intentionFiles)
    }

    func unattached() -> [(id: String, signal: String, words: String, since: Date)] {
        unavailableFileWatches.flatMap { signal, reading in (index?[signal] ?? []).map { ($0.id, signal, reading.words, reading.since) } }
    }

    private func takeAvailable(_ signal: String) -> Bool {
        guard unavailableFileWatches.removeValue(forKey: signal) != nil else { return false }
        NotificationCenter.default.post(name: AbilityStore.lastRunDidChange, object: nil)
        return true
    }

    func updateFileWatches(dataRoot: URL) {
        guard let epoch = lifecycle else { return }
        let wanted = wantedFileWatches
        let unavailable = unavailableFileWatches.count
        unavailableFileWatches = unavailableFileWatches.filter { wanted.contains($0.key) }
        if unavailableFileWatches.count != unavailable { NotificationCenter.default.post(name: AbilityStore.lastRunDidChange, object: nil) }
        for signal in Set(watches.keys).subtracting(wanted) where watches[signal]?.reservations == 0 {
            retireWatch(watches.removeValue(forKey: signal)?.task)
        }
        for signal in wanted {
            if watches[signal] == nil { startFileWatch(signal, dataRoot: dataRoot, epoch: epoch) }
            watches[signal]?.activate.resume()
        }
    }

    private func startFileWatch(_ signal: String, dataRoot: URL, epoch: UUID) {
        let file = String(signal.dropFirst("file.changed:".count))
        let ready = ScopedWaiter()
        let activate = ScopedWaiter()
        let task = Task {
            defer {
                if watches[signal]?.ready === ready {
                    if watches[signal]?.reservations == 0 { watches.removeValue(forKey: signal) }
                    else { watches[signal]?.ended = true }
                }
                ready.resume()
            }
            func reading(_ result: Result<(evidence: JSONValue, events: FileChangeEvents), SenseFailure>) -> Bool {
                guard lifecycle == epoch, !Task.isCancelled, watches[signal]?.ready === ready else { return false }
                watches[signal]?.reading = result
                ready.resume()
                return true
            }
            var last: [String: [Int64]]?
            var lastSkippedLinks = 0
            func unavailable(_ failure: SenseFailure) async {
                guard reading(.failure(failure)), wantedFileWatches.contains(signal) else { return }
                unavailableFileWatches[signal] = (failure.message, unavailableFileWatches[signal]?.since ?? Date())
                NotificationCenter.default.post(name: AbilityStore.lastRunDidChange, object: nil)
                let detail = "File watch unavailable: " + failure.message
                nativeLog("[wake] %@ %@", signal, detail)
                guard intentionFiles.contains(signal) else { return }
                await SenseNewsBoard.shared.keep(SenseNews(senseID: "file-watch", version: 1,
                    address: signal, summary: detail, at: Date(), observationID: file, whose: []))
            }
            func news(_ now: [String: [Int64]], available: Bool, edge: FileChangeEvents.Change?, skippedLinks: Int = 0) async {
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                if last == nil, !available, intentionFiles.contains(signal) {
                    await NativeAgentEngine.cognitionRuntime(for: dataRoot)?.carriedSignal(signal, payload: [:], readsOnly: true)
                }
                let paths = last.map { before in
                    Set(before.keys).union(now.keys).filter { before[$0] != now[$0] }.sorted()
                } ?? []
                let observed = edge?.observation?.generation
                let transient = last != nil && observed?.isDirectory != true
                    && (edge?.mixed == true || (now.isEmpty && observed?.exists == true))
                guard !paths.isEmpty || available || transient else { return }
                let changed: [JSONValue] = paths.prefix(50).map { path in
                    let change = last?[path] == nil ? "added" : now[path] == nil ? "removed" : "edited"
                    return .object(["path": .string(path), "change": .string(change)])
                }
                var payload: [String: JSONValue] = ["path": .string(paths.count == 1 ? paths[0] : file), "changed": .array(changed)]
                if skippedLinks > 0 { payload["skipped_symbolic_links"] = .int(Int64(skippedLinks)) }
                if available { payload["available"] = .bool(true) }
                if paths.count > 50 { payload["changed_more"] = .int(Int64(paths.count - 50)) }
                await self.signalled(signal, payload, dataRoot: dataRoot, epoch: epoch, fileEdge: edge)
            }
            let corner = SenseCorner.fileKind(URL(fileURLWithPath: file).pathExtension.lowercased())
            let repairs = EventDeadlinePhysiology.storeAndFileEvents(paths: [], notifications: [SensesHub.DidBecomeReady.name])
            var repairEdges = repairs.makeAsyncIterator()
            while !Task.isCancelled {
                do {
                    try await SensesHub.shared.waitUntilReady()
                    break
                } catch is CancellationError { return }
                catch {
                    guard self.lifecycle == epoch, !Task.isCancelled else { return }
                    await unavailable(SenseFailure(error, code: "source_unavailable"))
                    guard wantedFileWatches.contains(signal), await repairEdges.next() != nil else { return }
                }
            }
            do {
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                guard let provider = SensesHub.shared.source as? any SenseSourceWatchingProvider else {
                    throw SenseFailure(code: "source_unavailable", message: "The senses' file source is not installed.")
                }
                let stream = try await provider.changes(for: corner, address: file, operation: .init(turn: nil, passive: true))
                for await change in stream {
                    guard self.lifecycle == epoch, !Task.isCancelled else { return }
                    switch change {
                    case .changed(_, let observed, let edge):
                        guard let observed else {
                            await unavailable(SenseFailure(code: "source_unavailable", message: "The file source supplied no checked membership identity."))
                            continue
                        }
                        let skippedLinks = observed.skippedLinks
                        let note = "Skipped symbolic links while watching the folder (\(skippedLinks) total)."
                        var evidence: [String: JSONValue] = ["path": .string(file), "status": .string("watching"),
                            "skipped_symbolic_links": .int(Int64(skippedLinks))]
                        if skippedLinks > 0 { evidence["detail"] = .string(note) }
                        guard reading(.success((.object(evidence), observed.events))) else { return }
                        if last == nil { await activate.park() }
                        guard self.lifecycle == epoch, !Task.isCancelled else { return }
                        let available = takeAvailable(signal)
                        if available, intentionFiles.contains(signal) {
                            await SenseNewsBoard.shared.keep(SenseNews(senseID: "file-watch", version: 1,
                                address: signal, summary: "File watch available again.", at: Date(), observationID: file, whose: []))
                        }
                        if skippedLinks > 0, skippedLinks != lastSkippedLinks {
                            await SenseNewsBoard.shared.keep(SenseNews(senseID: "file-watch", version: 1,
                                address: signal, summary: note, at: Date(), observationID: file, whose: []))
                        }
                        await news(observed.files, available: available, edge: edge, skippedLinks: skippedLinks)
                        last = observed.files
                        lastSkippedLinks = skippedLinks
                    case .absent(let edge, let events):
                        let evidence: JSONValue = .object(["path": .string(file), "status": .string("waiting_for_path")])
                        guard reading(.success((evidence, events))) else { return }
                        if last == nil { await activate.park() }
                        guard self.lifecycle == epoch, !Task.isCancelled else { return }
                        let available = takeAvailable(signal)
                        if available, intentionFiles.contains(signal) {
                            await SenseNewsBoard.shared.keep(SenseNews(senseID: "file-watch", version: 1,
                                address: signal, summary: "File watch available again; watched path is absent.", at: Date(), observationID: file, whose: []))
                        }
                        await news([:], available: available, edge: edge)
                        last = [:]
                        lastSkippedLinks = 0
                    case .unavailable(let failure):
                        await unavailable(failure)
                    }
                }
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                if case .failure? = watches[signal]?.reading { return }
                await unavailable(SenseFailure(code: "source_unavailable",
                    message: "Source observation ended; a part/catalog change registers the source again."))
            } catch {
                guard self.lifecycle == epoch, !Task.isCancelled else { return }
                await unavailable(SenseFailure(code: "source_unavailable", message: error.localizedDescription))
            }
        }
        watches[signal] = FileWatch(task: task, ready: ready, activate: activate)
    }
}
