import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnInspectorFeed.swift` | Actor-owned turn marks, read when a phone summary is made, whole events only while someone watches, selection-keyed faces and phone summaries through LatestRead |

public actor TurnInspectorFeed {
    private var turns: [TurnMarks] = []
    private var watched: [TurnTraceEvent]?
    private var lastMarked: Int64?
    private var lastWatched: Int64?
    private var readIssue: String?
    private let marksRead = LatestRead()
    private let watchedRead = LatestRead()
    public var observationActive: Bool { watcher?.isArmed == true }

    private let lane: TurnTracePersistLane
    private var watcher: FileChangeWatcher?
    private var refreshTask: Task<Void, Never>?
    private var refreshRequested = false
    private struct Reader { var cutoff: Date?; var live = true; var face: InspectorFace? }
    private var readers: [UUID: Reader] = [:]
    private var replays: [Date: InspectorFace] = [:]
    private var replayReads: [Date: LatestRead] = [:]
    private let publication: AsyncStream<(FaceKey, InspectorFace)>.Continuation

    public init(dataRootOverride: URL? = nil, feed: FaceFeedSource) {
        lane = TurnTracePersistLane(dataRootOverride: dataRootOverride)
        let (stream, continuation) = AsyncStream.makeStream(of: (FaceKey, InspectorFace).self)
        publication = continuation
        Task.detached {
            for await (key, value) in stream { await feed.post(value, at: key) }
        }
    }

    isolated deinit {
        watcher?.cancel()
        refreshTask?.cancel()
        publication.finish()
    }

    public func start() {
        guard watcher == nil else { return }
        let database = lane.resolvedDataRoot().appendingPathComponent("experiences/experiences.sqlite")
        watcher = FileChangeWatcher(paths: [
            database, URL(fileURLWithPath: database.path + "-wal"), database.deletingLastPathComponent(),
        ], onFailure: { [weak self] _ in Task { await self?.publishObservationState() } }) { [weak self] _ in
            Task { await self?.scheduleRefresh() }
        }
    }

    public func stop() {
        watcher?.cancel()
        watcher = nil
        refreshTask?.cancel()
        refreshRequested = false
        publishObservationState()
    }

    public func rearmObservation() {
        guard !observationActive else { return }
        stop()
        start()
        scheduleRefresh()
    }

    public func showLive(reader id: UUID, after cutoff: Date?) {
        guard !Task.isCancelled else { return }
        start()
        let previous = readers[id].flatMap { $0.cutoff == cutoff ? $0.face : nil }
        readers[id] = Reader(cutoff: cutoff, face: previous)
        if watched == nil { scheduleRefresh() }
        publishLive(id)
    }

    public func removeReader(_ id: UUID) {
        readers.removeValue(forKey: id)
        if !isWatched { watched = nil }
    }

    private var isWatched: Bool { readers.values.contains(where: \.live) }

    public func readLive(after cutoff: Date?) async throws -> InspectorFace {
        let read = try await lane.events(.init(from: Self.window()))
        guard read.isClean else { throw CocoaError(.fileReadCorruptFile) }
        return liveFace(after: cutoff, events: read.events.filter { $0.turnId != "unknown" }, status: .ready, issue: nil)
    }

    public func showReplay(for date: Date, reader id: UUID) async {
        guard !Task.isCancelled else { return }
        start()
        readers[id] = Reader(cutoff: nil, live: false, face: nil)
        await loadReplay(for: date, reader: id)
    }

    private func publishLive(_ id: UUID) {
        guard let reader = readers[id], reader.live else { return }
        let observationIssue = observationActive ? nil : "Inspector cannot observe changes to its persisted traces."
        let issues = [readIssue, observationIssue].compactMap { $0 }
        let status: InspectorFace.Status = issues.isEmpty ? (watched == nil ? .reading : .ready) : .failed
        let face = liveFace(after: reader.cutoff, events: watched ?? [], status: status, issue: issues.isEmpty ? nil : issues.joined(separator: "\n"))
        guard reader.face != face else { return }
        readers[id]?.face = face
        publication.yield((.inspector(after: reader.cutoff), face))
    }

    private func liveFace(after cutoff: Date?, events: [TurnTraceEvent], status: InspectorFace.Status, issue: String?) -> InspectorFace {
        var face = InspectorFace()
        face.observationActive = observationActive
        face.issue = issue
        face.status = status
        let now = Date()
        let cards = TurnInspectorGrouping.group(events.filter { $0.ts > cutoff ?? .distantPast && $0.ts <= now })
        face.ids = cards.map(\.id)
        for card in cards { face.cards[card.id] = card }
        return face
    }

    public nonisolated static func replayDay(for date: Date) -> Date {
        TurnTracePersistLane.dayCalendar.startOfDay(for: date)
    }

    public func loadReplay(for date: Date, reader id: UUID) async {
        guard !Task.isCancelled, readers[id] != nil else { return }
        let date = Self.replayDay(for: date)
        let gate: LatestRead
        if let existing = replayReads[date] { gate = existing }
        else { gate = LatestRead(); replayReads[date] = gate }
        var face = replays[date] ?? InspectorFace()
        face.status = .reading; face.requestedDate = date; face.issue = nil
        gate.write { publishReplay(face, for: date) }
        _ = await gate.read({ () -> Result<(hasEvidence: Bool, unreadable: Int, cards: [InspectorTurnCard]), Error> in
            do { return .success(try await readReplay(for: date)) }
            catch { return .failure(error) }
        }, publish: { result in
            guard readers[id] != nil else { return }
            var next = replays[date] ?? face
            switch result {
            case .success(let read):
                next.status = .ready; next.issue = nil; next.loadedDate = date
                next.ids = read.cards.map(\.id)
                next.cards = [:]
                for card in read.cards { next.cards[card.id] = card }
                next.hasEvidence = read.hasEvidence; next.unreadable = read.unreadable
            case .failure(let error): next.status = .failed; next.issue = error.localizedDescription
            }
            publishReplay(next, for: date)
        })
    }

    private func publishReplay(_ face: InspectorFace, for day: Date) {
        var face = face
        face.observationActive = observationActive
        guard replays[day] != face else { return }
        replays[day] = face
        publication.yield((.inspectorReplay(day: day), face))
    }

    private func publishObservationState() {
        for id in Array(readers.keys) { publishLive(id) }
        for (day, face) in replays { publishReplay(face, for: day) }
    }

    private func readReplay(for date: Date) async throws -> (hasEvidence: Bool, unreadable: Int, cards: [InspectorTurnCard]) {
        let calendar = TurnTracePersistLane.dayCalendar
        let from = calendar.startOfDay(for: date)
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: from) else { throw CocoaError(.fileReadUnknown) }
        let through = Date(timeIntervalSince1970: nextDay.timeIntervalSince1970.nextDown)
        let read = try await lane.events(.init(from: from, through: through))
        let events = read.events.filter { $0.ts < nextDay && $0.turnId != "unknown" }
        return (!events.isEmpty || read.unreadable > 0, read.unreadable, TurnInspectorGrouping.group(events))
    }

    public func summaryData() async throws -> Data {
        let from = try Self.window(), held = turns, last = lastMarked
        let read = try await marksRead.read {
            try await lane.store.reading { try TurnMarks.read(from: from, after: last, into: held, in: $0) }
        } publish: { read in
            turns = read.turns
            lastMarked = read.lastSeq
        }
        return try TurnSummaryComputer.compute(from: TurnMarks.settled(read.turns, by: Date()))
    }

    private static func window() throws -> Date {
        let calendar = TurnTracePersistLane.dayCalendar
        guard let from = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date())) else { throw CocoaError(.fileReadUnknown) }
        return from
    }

    private func readWatched() async {
        _ = await watchedRead.read { () -> Result<(events: [TurnTraceEvent], lastSeq: Int64?), Error> in
            do { return .success(try await readNew()) }
            catch { return .failure(error) }
        } publish: { result in
            switch result {
            case .success(let read):
                watched = isWatched ? read.events : nil
                lastWatched = read.lastSeq
                readIssue = nil
            case .failure(let error): readIssue = error.localizedDescription
            }
            publishObservationState()
        }
    }

    private func readNew() async throws -> (events: [TurnTraceEvent], lastSeq: Int64?) {
        let from = try Self.window()
        var held = (watched ?? []).filter { $0.ts >= from }
        var last = watched == nil ? nil : lastWatched
        let limit = 2_000
        while true {
            let read = try await lane.events(.init(from: from, after: last ?? 0, limit: limit))
            guard read.isClean else { throw CocoaError(.fileReadCorruptFile) }
            held.append(contentsOf: read.events.filter { $0.turnId != "unknown" })
            last = read.lastSeq ?? last
            if read.events.count < limit { return (held, last) }
        }
    }

    private func scheduleRefresh() {
        guard isWatched else { return }
        refreshRequested = true
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in await self?.drainRefreshes() }
    }

    private func drainRefreshes() async {
        defer { refreshTask = nil; if refreshRequested { scheduleRefresh() } }
        while refreshRequested, !Task.isCancelled {
            refreshRequested = false
            await readWatched()
        }
    }
}
