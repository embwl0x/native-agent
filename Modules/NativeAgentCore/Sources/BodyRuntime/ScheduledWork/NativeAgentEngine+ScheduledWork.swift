import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import MacNerves
import DeskCore
import MindCore
import PersistenceCore
// Blueprint: | `NativeAgentEngine+ScheduledWork.swift` | Attention's night (as many dreams as the day needs, one matter for them all; each dream written reaches the mind through the record, as the owed happening its publication posts; a dream pass asked for by day runs the same way) and the clock's part schedules, watches, scans and helpers |

extension NativeAgentEngine {
    static let calendarWatchWork = "scheduler:watch:" + ScheduledReads.calendarAction + ":on_change"

    public static func clockWork(dataRoot: URL) -> ClockWork {
        ClockWork(root: dataRoot, attentionRouter: { NativeAgentEngine.forRoot(dataRoot).ports.backgroundWork.attention })
    }

    static func registerClockOwners(dataRoot: URL) async {
        let root = dataRoot.standardizedFileURL
        await NativeAgentEngine.live.bots.attach()
        await handleClockOwners(dataRoot: root)
        let changes = NotificationCenter.default.invalidations(for: AbilityStore.DidChange.self)
        await declarePartTimes(dataRoot: root)
        await retainLaunchWork {
            for await _ in changes { await declarePartTimes(dataRoot: root) }
        }
    }

    static let mindClockOwners = ["part", "watch", "scan"]

    static func releaseClockOwners(dataRoot: URL) async {
        let clock = OneClock.at(dataRoot.standardizedFileURL)
        for owner in mindClockOwners + [MyQueueReady.owner] { await clock.release(owner) }
    }

    static func handleClockOwners(dataRoot: URL) async {
        let root = dataRoot.standardizedFileURL
        let clock = OneClock.at(root)
        await clock.handle("part") { time, instant in
            guard let part = time.payload?.objectValue?["part"]?.stringValue, let signal = time.payload?.objectValue?["signal"]?.stringValue else {
                ModuleLog.app("[clock] %@ carries no part and signal; nothing was posted", time.id)
                return
            }
            let store = AbilityStore(dataRoot: root)
            if try await store.scheduledWakeClaimed(part: part, clock: time.id, at: instant) { return }
            guard let wake = try await PartWakeCoordinator.shared.scheduled(signal, part: part, clock: time.id, at: instant, dataRoot: root) else { return }
            await wake.value
            guard try await store.scheduledWakeClaimed(part: part, clock: time.id, at: instant) else { throw CancellationError() }
        }
        await clock.handle("scan") { time, _ in try await scan(time, dataRoot: root) }
        guard !Task.isCancelled else { return }
        let attached = ContinuousClock.now
        await clock.handle("watch", attached: attached) { time, _ in try await watch(time, dataRoot: root) }
        await retainLaunchWork {
            await deliverEventKitWatches(dataRoot: root, signalledAt: attached)
        }
    }

    static func deliverEventKitWatches(dataRoot: URL, signalledAt: ContinuousClock.Instant) async {
        async let reminders: Void = deliverEventKitWatch(ScheduledReads.remindersRecipeID, dataRoot: dataRoot, signalledAt: signalledAt)
        async let calendar: Void = deliverEventKitWatch(ScheduledReads.calendarRecipeID, dataRoot: dataRoot, signalledAt: signalledAt)
        _ = await (reminders, calendar)
    }

    static func deliverEventKitWatch(_ recipeID: String, dataRoot root: URL, signalledAt: ContinuousClock.Instant) async {
        guard !Task.isCancelled else { return }
        do { try await ScheduledReads.deliverEventKitWatch(recipeID, dataRoot: root, signalledAt: signalledAt) }
        catch {
            ModuleLog.app("[watch] %@ could not be read: %@", recipeID, error.localizedDescription)
        }
    }


    public static func sleep(dataRoot: URL, attended: Attended? = nil) async -> MindStream.NightOutcome {
        guard let stream = live.mind?.stream else { return .failed(cause: "The mind starts when setup finishes; there is no mind to sleep yet.") }
        return await sleep(dataRoot: dataRoot, attended: attended, on: stream)
    }

    public static func dreamNow(dataRoot: URL) async throws -> [String: Any] {
        let root = dataRoot.standardizedFileURL
        return try await runDream(dataRoot: root, trigger: .manual,
            parent: Turn(dataRoot: root, id: Turn.mintID(), session: Attention.stream))
    }

    static func sleep(dataRoot: URL, attended: Attended? = nil, on stream: MindStream) async -> MindStream.NightOutcome {
        let root = dataRoot.standardizedFileURL
        return await stream.night(attended: attended) { parent, beganAt in
            let evidence = await captureNightEvidence(dataRoot: root, at: beganAt)
            await dreamTheNight(dataRoot: root, parent: parent, beganAt: beganAt, evidence: evidence)
            await nightREM(dataRoot: root)
            return await EngineSleep.night(dataRoot: root, evidence: evidence)
        }
    }

    private static func captureNightEvidence(dataRoot root: URL, at beganAt: Date) async -> SurpriseReading.Capture? {
        var lowers: [Date] = []
        var upper = max(Date(), beganAt)
        do {
            let cutoff = try await DreamDiary(dataRoot: root).readCutoff()
            let mark = cutoff?.lastDreamedAt ?? beganAt.addingTimeInterval(-86_400)
            let retentionFloor = beganAt.addingTimeInterval(-14 * 86_400)
            let dreamLower: Date
            if let materialMark = cutoff?.materialThrough, materialMark > mark,
               !DreamCycleRunner.mayHaveRecentMessages(since: mark, dataRoot: root) {
                dreamLower = materialMark
            } else {
                dreamLower = max(mark, retentionFloor)
            }
            lowers.append(dreamLower)
        } catch {
            ModuleLog.app("[night] dream consolidation window unavailable: %@", error.localizedDescription)
        }
        do {
            let nightCursor = try await EngineSleep.parseNightCursor(dataRoot: root, now: beganAt).cursor
            if nightCursor.since < nightCursor.through {
                lowers.append(nightCursor.since)
                if nightCursor.through > upper { upper = nightCursor.through }
            }
        } catch {
            ModuleLog.app("[night] sleep cursor unavailable: %@", error.localizedDescription)
        }
        guard let lower = lowers.min(), lower < upper else { return nil }
        return await SurpriseReading.capture(dataRoot: root, since: lower, through: upper, unboundedUpper: true)
    }

    func nextNightReading() async -> [String: JSONValue] {
        var reading: [String: JSONValue]
        do {
            let sense = try await Self.requiredMind(for: dataRoot).nextNight()
            guard let facts = sense.objectValue else { throw PersistenceCoreError.ioFailure("The night sense returned no fields.") }
            reading = facts
        } catch {
            reading = ["state": .string("unavailable"), "reason": .string(error.localizedDescription)]
        }
        do {
            let enabled = try await cognitionView.dreamEnabled()
            reading["dream"] = .object(["state": .string(enabled ? "enabled" : "off")])
        } catch {
            reading["dream"] = .object(["state": .string("unavailable"), "reason": .string(error.localizedDescription)])
        }
        return reading
    }

    private static func dreamTheNight(
        dataRoot root: URL, parent: Turn, beganAt: Date, evidence: SurpriseReading.Capture?
    ) async {
        var dreams: [[String: Any]] = []
        var detail: String?
        var share = DreamNightShare(id: UUID())
        do {
            var response: [String: Any]
            repeat {
                response = try await runDream(
                    dataRoot: root, parent: parent, beganAt: beganAt, surface: false, evidence: evidence, night: share
                )
                dreams.append(response)
                if share.total == nil { share.total = response["nightTotal"] as? Int }
                share.covered += response["nightCovered"] as? Int ?? 0
            } while response["status"] as? String != "stopped" && response["remedy"] == nil
                && response["moreMessagesRemain"] as? Bool == true && response["entriesWritten"] as? Int ?? 0 > 0
            if response["remedy"] == nil, (response["skipReason"] as? String) == "already_running" {
                detail = "another dream run held the reservation while the night began"
            }
        } catch DreamREMCycleError.cycleDisabled(_, _) {
        } catch DreamREMCycleError.afterDreaming(let failure, _) {
            detail = failure
        } catch is CancellationError {
        } catch {
            detail = JSONValue.describe(error)
        }
        if var night = dreams.last(where: { $0["skipReason"] as? String != "already_running" }) ?? dreams.last {
            night["entriesWritten"] = dreams.reduce(0) { $0 + ($1["entriesWritten"] as? Int ?? 0) }
            night["sessionsProcessed"] = dreams.map { $0["sessionsProcessed"] as? Int ?? 0 }.max() ?? 0
            night["errors"] = dreams.flatMap { $0["errors"] as? [String] ?? [] }
            do { _ = try await surfaceDream(night, dataRoot: root) } catch { detail = detail ?? JSONValue.describe(error) }
        }
        guard let detail else { return }
        await RepairOwed.owe(root, id: "night-dream-repair:" + UUID().uuidString, kind: .run, steeredBy: [],
            operation: "dream", owner: "attention > night",
            words: "The night's dream remains owed: " + detail, nextCall: ToolFailureError.call("app", ["action": .string("mind.dream")])).value
    }

    private static func nightREM(dataRoot root: URL) async {
        do {
            let result = try await runRemWithEvidence(dataRoot: root, force: false)
            _ = try await clockWork(dataRoot: root).surfaceREMResult(result.response)
            if let evidence = result.completionEvidence {
                await RepairOwed.settle(root, operation: "rem", evidence: evidence).value
            }
        } catch DreamREMCycleError.cycleDisabled(_, _) {
            return
        } catch is CancellationError {
            return
        } catch {
            await RepairOwed.owe(root, id: "night-rem-repair:" + UUID().uuidString, kind: .run, steeredBy: [],
                operation: "rem", owner: "attention > night",
                words: "The night's REM pass did not complete: " + error.localizedDescription,
                nextCall: ToolFailureError.call("app", ["action": .string("mind.rem")])).value
        }
    }


    private static func watch(_ time: OneClock.Time, dataRoot root: URL) async throws {
        let payload = time.payload?.objectValue ?? [:]
        let name = payload["name"]?.stringValue ?? time.id
        let operation = "clock:" + time.id
        do {
            guard let action = payload["actionId"]?.stringValue else {
                throw PersistenceCoreError.ioFailure("The watch \(time.id) names no action to read.")
            }
            if time.isSourceDriven {
                try Task.checkCancellation()
                _ = try ScheduledReads.checkedPayload(time)
            }
            let (output, next, complete) = try await read(action: action, input: payload["input"]?.objectValue ?? [:],
                sourceDriven: time.isSourceDriven, dataRoot: root)
            let seen = payload["seen"]?.arrayValue?.compactMap(\.stringValue)
            try await ScheduledReads.checkCurrent(time, dataRoot: root)
            let read = try await ClockWork.watch(id: time.id, name: name, actionId: action, seen: seen, output: output, complete: complete)
            if time.isSourceDriven, action == ScheduledReads.calendarAction {
                try Task.checkCancellation()
                try await ScheduledReads.remember(seen: read.seen, read: time, sourceDeadline: next, dataRoot: root)
            } else {
                try await ScheduledReads.remember(seen: read.seen, read: time, dataRoot: root)
            }
            await RepairOwed.settle(root, operation: operation, evidence: .init(source: "clock", id: time.id)).value
        } catch {
            if Task.isCancelled || error is CancellationError { throw error }
            try await RepairOwed.oweChecked(root, id: "watch-read:" + time.id + ":" + UUID().uuidString, kind: .run, operation: operation,
                owner: "clock/times.json > " + time.id, words: "The watch \(name) did not read: \(error.localizedDescription)",
                nextCall: ToolFailureError.call("app", ["action": .string("schedule.list")]))
            if time.isSourceDriven, payload["actionId"]?.stringValue == ScheduledReads.calendarAction {
                let retry = Date().addingTimeInterval(900)
                if time.sourceDeadline.map({ $0 <= Date() || $0 > retry }) ?? true {
                    try await ScheduledReads.setSourceDeadline(retry, read: time, ifUnchanged: true, dataRoot: root)
                }
            }
        }
    }

    private static func scan(_ time: OneClock.Time, dataRoot root: URL) async throws {
        let operation = "clock:" + time.id
        do {
            var payload = try ScheduledReads.checkedPayload(time)
            let seen = payload.removeValue(forKey: "seen")?.arrayValue?.compactMap(\.stringValue) ?? []
            payload["name"] = nil
            payload["made"] = nil
            try await ScheduledReads.checkCurrent(time, dataRoot: root)
            let posted = try await clockWork(dataRoot: root).scan(id: time.id, payload: payload, seen: seen)
            try await ScheduledReads.remember(seen: posted, read: time, dataRoot: root)
            await RepairOwed.settle(root, operation: operation, evidence: .init(source: "clock", id: time.id)).value
        } catch {
            if Task.isCancelled || error is CancellationError { throw error }
            try await RepairOwed.oweChecked(root, id: "scan:" + time.id + ":" + UUID().uuidString, kind: .run, operation: operation,
                owner: "clock/times.json > " + time.id, words: "The proactive scan \(time.id) did not complete: \(error.localizedDescription)",
                nextCall: ToolFailureError.call("app", ["action": .string("schedule.list")]))
        }
    }

    private static func read(action: String, input: [String: JSONValue], sourceDriven: Bool, dataRoot: URL) async throws
        -> (JSONValue, Date?, Bool) {
        let calendar = sourceDriven && action == ScheduledReads.calendarAction
        return try await NativeAgentEngine.live.withPartDoor(envelope: .native(calendar ? calendarWatchWork : "scheduler:watch:" + action),
            traced: true) { door in
            if let refusal = SchedulerJobNormalizer.watchRefusal(action: action, input: input, turn: door.turn) {
                throw PartCallError(code: "not_a_read", message: refusal)
            }
            let result = try await door.perform("app", ["action": .string(action), "args": .object(input)])
            let answer = sourceDriven ? ToolResult.stepAnswer(result).objectValue : nil
            if sourceDriven {
                try Task.checkCancellation()
                if !calendar, (answer?["source"] == .string("eventkit") && answer?["status"] == .string("needs_permission"))
                    || (answer?["integration"] == .string(MacIntegrationID.reminders) && answer?["reason"] == .string("operator_permission_off")) {
                    await NativeAgentEngine.forRoot(dataRoot).macIntegration.refreshAfterRemindersDenial()
                }
            }
            let reply = ToolResult(result)
            let exactStatus = reply.payload.objectValue?["status"]?.stringValue?.lowercased() == reply.status
            let skipped = exactStatus && (reply.said("skipped") || reply.said("needs_input"))
            guard !reply.outcome.isFailure && !(reply.outcome == .unknown && skipped) else {
                throw PartCallError(code: "read_failed", message: "\(action) did not read: "
                    + ChatToolOutcome.displaySummary(result: reply.payload)
                    + (ChatToolOutcome.remedy(reply.payload).map { " " + $0 } ?? ""))
            }
            if reply.payload.objectValue?["action"] == .string("studio.recall") {
                let studio = ToolResult.stepAnswer(result)
                guard let fields = studio.objectValue, case .array? = fields["entries"],
                      fields["coverage"] != .string("partial"), fields["corrections_unreadable"] != .bool(true),
                      ChatToolOutcome.hasReadEvidence(studio, completeOnly: true, withinPage: true) else {
                    throw PartCallError(code: "watch_read_incomplete", message: "Studio supplied no complete journal reading for this watch.")
                }
            }
            guard sourceDriven else { return (reply.payload, nil, false) }
            guard answer?["status"] == .string("completed"), answer?["source"] == .string("eventkit"),
                  case .array(let rows)? = answer?[calendar ? "events" : "reminders"],
                  rows.allSatisfy({ $0.objectValue?["id"]?.stringValue?.isEmpty == false }) else {
                throw PartCallError(code: "watch_read_unknown",
                    message: "The observation is unknown because \(action) supplied no checked EventKit rows.")
            }
            let complete = calendar ? answer?["truncated"] == .bool(false)
                : answer?["next_offset"] == .null && (answer?["offset"] ?? .int(0)) == .int(0)
            guard calendar else { return (.array(rows), nil, complete) }
            let entry = answer?[LocalPIMConnectorActions.nextWindowEntryKey]
            if entry == .null { return (.array(rows), nil, complete) }
            guard let seconds = entry?.finiteDoubleValue else {
                throw PartCallError(code: "watch_read_unknown", message: "Calendar supplied no checked window-entry reading.")
            }
            return (.array(rows), Date(timeIntervalSinceReferenceDate: seconds), complete)
        }
    }


    private static func declarePartTimes(dataRoot root: URL) async {
        let clock = OneClock.at(root)
        do {
            let files = try AbilityStore(dataRoot: root).files(includeProposals: false)
            let declared = try await clock.times(owner: "part")
            var wanted: Set<String> = []
            for file in files {
                for signal in file.wakes where signal.hasPrefix("schedule:") {
                    let id = "part:\(file.id):\(signal.dropFirst("schedule:".count))"
                    let zone = TimeZone.current
                    let fields: JSONValue = .object(["type": .string("cron"), "expression": .string(String(signal.dropFirst("schedule:".count)))])
                    guard let rhythm = SchedulerJobNormalizer.rhythm(fields, zone: zone),
                          let next = SchedulerJobNormalizer.nextOccurrence(rhythm, after: Date(), zone: zone) else {
                        ModuleLog.app("[clock] %@ wakes on %@, which is not a five-field cron; it is not on the clock", file.id, signal)
                        continue
                    }
                    wanted.insert(id)
                    if declared.contains(where: { $0.id == id }) { continue }
                    try await clock.declare(.init(id: id, rhythm: rhythm, next: next, zone: zone,
                                                  payload: .object(["part": .string(file.id), "signal": .string(signal)])))
                }
            }
            for time in declared where !wanted.contains(time.id) { try await clock.withdraw(time.id) }
        } catch {
            ModuleLog.app("[clock] part schedules were left as they are: %@", error.localizedDescription)
        }
    }

}
