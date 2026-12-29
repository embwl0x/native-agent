import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
import ProviderRouting
// Blueprint: | `ReplyRecovery.swift` | Route wakes and deadlines to pending replies, saved destinations, requested results, conversations and pickup. |

struct ReplyRecovery: EventDeadlineLoopRunner {
    struct ResultsChanged: BodyRootMessage { let root: URL }
    struct PickupChanged: BodyRootMessage { let root: URL }

    let dataRoot: URL
    let port = EngineBackgroundWorkPort()
    let loopId = "reply_recovery"
    let wake: OrganWake = .onChange
    var reconcileBeforeDeadline: Bool { true }
    private let signals = Signals()

    init(dataRoot: URL) { self.dataRoot = dataRoot }

    private enum Work: String, CaseIterable, Sendable {
        case routes, receipts, telegram, slack, results, conversations, notices
    }

    private actor Signals {
        private var pending = Set(Work.allCases)
        private var deadlines: [Work: Date] = [:]
        private var launching = true
        private var rollups = false

        func request(_ work: Set<Work>) { pending.formUnion(work) }
        func take(at now: Date) -> (work: Set<Work>, launch: Bool) {
            for (work, date) in deadlines where date <= now { pending.insert(work) }
            if pending.contains(.routes) { pending.insert(.results) }
            if rollups && pending.contains(.receipts) { pending.insert(.notices) }
            defer { pending.removeAll() }
            return (pending, launching)
        }
        func completed(_ work: Work, next: Date?) {
            deadlines[work] = next
            if work == .receipts { launching = false }
        }
        func waitingOnDesk(_ work: Work) { deadlines[work] = nil }
        func failed(_ work: Work, at now: Date) { deadlines[work] = now }
        func checkRollups(_ remaining: Bool) { rollups = remaining }
        func next() -> Date? { deadlines.values.min() }
    }

    func shutdown() async { await port.stopAgentConversations() }

    func tickOutcome() async -> LoopTickOutcome {
        let now = Date()
        await AgentJobFlights.shared.checkPickups(in: dataRoot, now: now)
        let due = await signals.take(at: now)
        var failures: [String] = []
        for work in Work.allCases where due.work.contains(work) {
            if Task.isCancelled { return .skipped(reason: "Reply recovery cancelled", healthNeutral: true) }
            do {
                var next: Date?
                switch work {
                case .routes:
                    try ProviderStreamGuardConfig.fromEnvironment().validate()
                    try await port.reconcileReplyDeliveries(dataRoot: dataRoot)
                    let window = try TurnQuietHoursWindow.checkedRead(dataRoot: dataRoot)
                    let quiet = [now, Date()].first { window?.contains(hour: Calendar.current.component(.hour, from: $0)) == true }
                    next = quiet.flatMap { window?.end(after: $0) }
                case .receipts:
                    try await reconcileChanges(launch: due.launch)
                case .telegram:
                    try await fileFailedReplies(TelegramUpdateInbox.failedReplyClaims(dataRoot: dataRoot),
                        route: "telegram", destination: "on Telegram")
                case .slack:
                    try await fileFailedReplies(SlackInboundDeliveryJournal.failedReplyClaims(dataRoot: dataRoot),
                        route: "slack", destination: "on Slack")
                case .results:
                    try await port.retryRequestedResults(dataRoot: dataRoot)
                case .conversations:
                    try ProviderStreamGuardConfig.fromEnvironment().validate()
                    try await port.reconcileAgentConversations()
                    next = try await nextDeskWait(checkedAt: now)
                case .notices:
                    next = try await settleNotices(now: now)
                }
                await signals.completed(work, next: next)
            } catch is CancellationError { return .skipped(reason: "Reply recovery cancelled", healthNeutral: true) }
            catch is DeskHoldConflict where work == .receipts || work == .telegram || work == .slack {
                await signals.waitingOnDesk(work)
            } catch {
                failures.append("\(work.rawValue): \(error.localizedDescription)")
                if work != .results { await signals.failed(work, at: now) }
            }
        }
        return failures.isEmpty ? .completed(result: nil) : .failed(error: failures.joined(separator: "\n"))
    }

    func physiologyEvents() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let journal = StoreChangeBus.shared.changes()
            let network = NetworkSense.changes
            let sources: [(AsyncStream<Void>, Set<Work>)] = [
                (EventDeadlinePhysiology.storeAndFileEvents(paths: [], notifications: [PickupChanged.name]), []),
                (EventDeadlinePhysiology.storeAndFileEvents(paths: [], notifications: [ResultsChanged.name]), [.results]),
                (EventDeadlinePhysiology.storeAndFileEvents(paths: [
                    DataRootPaths.chatSessionIndex(in: dataRoot), dataRoot.appendingPathComponent("user_prefs.json"),
                    PhoneReceipts.url(dataRoot: dataRoot)
                ], notifications: [.NSSystemTimeZoneDidChange, .NSSystemClockDidChange]), [.routes, .conversations]),
                (EventDeadlinePhysiology.storeAndFileEvents(paths: DeskStore(dataRoot: dataRoot).holdPaths),
                    [.receipts, .telegram, .slack]),
                (EventDeadlinePhysiology.storeAndFileEvents(paths: [SlackInboundDeliveryJournal.path(dataRoot: dataRoot)]),
                    [.routes, .slack]),
                (EventDeadlinePhysiology.storeAndFileEvents(paths: [
                    AgentConversationStore(dataRoot: dataRoot).fileURL, AgentPeerStore(dataRoot: dataRoot).fileURL,
                    dataRoot.appendingPathComponent("bots/run-queue.json"), dataRoot.appendingPathComponent("bots/shelf-index.json"),
                    dataRoot.appendingPathComponent("desk/desk_ops.jsonl")
                ], notifications: [BotRunQueue.DidChange.name, ShelfStore.DidChange.name]), [.conversations, .results])
            ]
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    for (stream, work) in sources {
                        group.addTask {
                            for await _ in stream {
                                guard !Task.isCancelled else { return }
                                await signals.request(work)
                                continuation.yield(())
                            }
                        }
                    }
                    group.addTask {
                        for await up in network where up {
                            guard !Task.isCancelled else { return }
                            await signals.request([.routes, .conversations])
                            continuation.yield(())
                        }
                    }
                    group.addTask {
                        for await change in journal where change.store == .replyDelivery {
                            guard !Task.isCancelled else { return }
                            guard let path = NativeAgentWorkspaceRoot.relativePath(change.path.standardizedFileURL.path,
                                under: dataRoot.standardizedFileURL.path), !path.isEmpty else { continue }
                            var work: Set<Work> = [.routes]
                            if path == Asked.relativePath { work.insert(.receipts) }
                            if path.hasPrefix("telegram/") { work.insert(.telegram) }
                            if change.path == AgentConversationStore(dataRoot: dataRoot).fileURL { work.insert(.conversations) }
                            await signals.request(work)
                            continuation.yield(())
                        }
                    }
                    _ = await group.next()
                    group.cancelAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func nextMeaningfulDeadline(after now: Date) async -> Date? {
        let pickup = await AgentJobFlights.shared.nextPickup(in: dataRoot)
        let next = await signals.next()
        return [pickup, next].compactMap { $0 }.min()
    }

    private func nextDeskWait(checkedAt: Date) async throws -> Date? {
        let items = try await DeskStore(dataRoot: dataRoot).liveState().items
        let byHandle = Dictionary(uniqueKeysWithValues: items.map { ($0.handle, $0) })
        return items.lazy.filter {
            !$0.status.isTerminal && $0.continuation?.state == .ready && $0.continuation?.reason == DeskContinuation.parkedReason
        }.compactMap { item -> Date? in
            var seen: Set<String> = []
            var current: DeskItem? = item
            var latest = checkedAt
            while let row = current, seen.insert(row.handle).inserted {
                if let until = row.deferUntil.flatMap(DeskSequencing.parseDeferStamp) { latest = max(latest, until) }
                current = row.parent.flatMap { byHandle[$0] }
            }
            return latest > checkedAt ? latest : nil
        }.min()
    }

    private func settleNotices(now: Date) async throws -> Date? {
        var expiry: Date?, remaining = false
        var known: Set<String>?
        for matter in try await ForPerson.at(dataRoot).matters() {
            guard matter.face?.from == "delegation_outcome",
                  ForPerson.reading(matter) == .unread || ForPerson.reading(matter) == .read else { continue }
            if let marker = matter.id.range(of: ":adverse-rollup:") {
                let source = String(matter.id[..<marker.lowerBound].dropFirst("delegation-outcome:".count))
                if known == nil {
                    let (rows, sources) = WorkGiven.receipts(root: dataRoot)
                    guard sources.allSatisfy({ $0.status == "available" }) else {
                        throw PersistenceCoreError.ioFailure("Reply evidence for a saved notice is incomplete.")
                    }
                    known = Set(rows.map(\.identity))
                }
                let refs = (matter.evidence + matter.claims.flatMap(\.evidence)).filter { $0.source == Matter.delegations }
                guard !refs.isEmpty, refs.allSatisfy({ $0.id.hasPrefix(source + ":") && known?.contains($0.id) == true }) else {
                    remaining = true
                    continue
                }
            } else {
                guard !matter.id.contains("-rollup:"), matter.face?.row?.tone == .failed || matter.owes["decide"] != nil,
                      let at = NativeTimestampFormat.parseISO8601FractionalFirst(matter.at) else { continue }
                let end = at.addingTimeInterval(7 * 86_400)
                if end > now { expiry = min(expiry ?? end, end); continue }
            }
            try await BodyNotice.resolve(matter, dataRoot: dataRoot)
        }
        await signals.checkRollups(remaining)
        return expiry
    }
}
