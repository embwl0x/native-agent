import MindCore
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import NativeAgentShared
// Blueprint: | `NativeCognitionRuntime+Rhythm.swift` | Track verified-user rhythm and sense when night is due |


struct RhythmRuntimeState: Sendable {
    var value: PersonRhythm?
    var observation: Task<Void, Never>?
    var refresh: Task<Void, Never>?
    var dirty = false
    var awakeSince: Date?
    var asleepSince: Date?
    var present = false
    var day: Date?
    var due: Date?
    var dueClaim: PersonRhythm.Claim?
    var zone: String?
    var nightDue: Date?
}

extension NativeCognitionRuntime {
    private enum RhythmLoad: Equatable { case cached, checked, repairing }

    func startRhythmObservation() {
        guard !isAdmissionClosed, rhythm.observation == nil else { return }
        let events = EventDeadlinePhysiology.storeAndFileEvents(paths: [UserTurnStamp.url(dataRoot)])
        rhythm.awakeSince = now()
        rhythm.observation = Task { [weak self] in
            await self?.rhythmChanged()
            for await _ in events {
                guard !Task.isCancelled else { return }
                await self?.rhythmChanged()
            }
        }
    }

    func rhythmChanged() async {
        guard !isAdmissionClosed else { return }
        rhythm.dirty = true
        await rescheduleResidualRepairDeadline()
    }

    public func rhythmPresenceChanged(here: Bool) async {
        guard !isAdmissionClosed else { return }
        let at = now()
        do {
            try refreshRhythmInterval(at: at)
            rhythm.present = here
            if here { try observeRhythmActivity(.init(at: at, door: "presence")) }
        } catch { reportRhythmFailure(error); return }
        await rhythmChanged()
    }

    public func rhythmAwakeChanged(awake: Bool, here: Bool?) async {
        guard !isAdmissionClosed else { return }
        let at = now()
        do {
            try refreshRhythmInterval(at: at)
            if awake, let slept = rhythm.asleepSince {
                var value = try loadRhythm()
                value.observed(from: slept, to: at, present: false)
                try value.recompute(at: at)
                rhythm.value = value
            }
            rhythm.asleepSince = awake ? nil : at
            rhythm.awakeSince = awake ? at : nil
            rhythm.present = awake && here == true
            if rhythm.present { try observeRhythmActivity(.init(at: at, door: "presence")) }
        } catch { reportRhythmFailure(error); return }
        await rhythmChanged()
    }

    private func loadRhythm(_ mode: RhythmLoad = .cached) throws -> PersonRhythm {
        if let value = rhythm.value, mode == .cached { return value }
        let retained = Result { try PersonRhythm.load(dataRoot) }
        switch retained {
        case .success(let saved):
            if let value = rhythm.value ?? saved { return value }
        case .failure(let error):
            reportRhythmFailure(error)
            guard mode == .repairing else { throw error }
        }
        let at = now()
        var value = PersonRhythm(at: at)
        let rows = try ChatHistoryIndex.shared(dataRoot: dataRoot).ownerActivity(
            since: at.addingTimeInterval(-30 * 86_400), until: at,
            telegramOwnerUserId: TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot, resolveCredential: false)?.ownerUserId)
        try value.coldStart(rows.map { .init(at: $0.at, door: $0.door) }, at: at)
        if case .failure = retained {
            try value.save(dataRoot)
            rhythm.day = nil
        }
        return value
    }

    func knownRhythm() -> PersonRhythm? {
        do { return try rhythm.value ?? PersonRhythm.load(dataRoot) }
        catch { reportRhythmFailure(error); return nil }
    }

    func usualQuiet(from: Date, to: Date) -> TimeInterval {
        do { return try (rhythm.value ?? PersonRhythm.load(dataRoot))?.usualQuiet(from: from, to: to) ?? 0 }
        catch { reportRhythmFailure(error); return 0 }
    }

    private func refreshRhythmInterval(at: Date, load: RhythmLoad = .cached) throws {
        var value = try loadRhythm(load)
        if value.timeZone != TimeZone.current.identifier { try value.recompute(at: at) }
        let calendar = Calendar.current
        if let since = rhythm.awakeSince {
            if rhythm.present, let claim = value.claims.first(where: { $0.kind == .quiet }) {
                var cursor = max(since, at.addingTimeInterval(-86_400))
                while cursor < at, let hour = calendar.dateInterval(of: .hour, for: cursor) {
                    if claim.contains(hour: calendar.component(.hour, from: cursor)) {
                        try keepRhythmBreak("quiet", claim: claim, at: cursor, calendar: calendar, in: &value)
                    }
                    cursor = min(at, hour.end)
                }
            }
            value.observed(from: since, to: at, present: rhythm.present)
            rhythm.awakeSince = at
        }
        try value.recompute(at: at)
        rhythm.value = value
    }

    private func observeRhythmActivity(_ activity: PersonRhythm.Activity) throws {
        var value = try loadRhythm()
        if value.timeZone != TimeZone.current.identifier { try value.recompute(at: now()) }
        let calendar = Calendar.current
        let h = calendar.component(.hour, from: activity.at)
        if let claim = value.claims.first(where: { $0.kind == .quiet && $0.contains(hour: h) }) {
            try keepRhythmBreak("quiet", claim: claim, at: activity.at, calendar: calendar, in: &value)
        }
        value.activity(activity)
        try value.recompute(at: now())
        rhythm.value = value
    }

    private func keepRhythmBreak(
        _ kind: String, claim: PersonRhythm.Claim, at: Date, calendar: Calendar, in value: inout PersonRhythm
    ) throws {
        let day = calendar.startOfDay(for: at)
        let parts = calendar.dateComponents([.year, .month, .day], from: at)
        guard let year = parts.year, let month = parts.month, let date = parts.day else { throw CocoaError(.coderReadCorrupt) }
        let id = "rhythm:\(kind):\(year)-\(month)-\(date)"
        guard value.breaks[id] == nil else { return }
        value.breaks[id] = day
        value.pending[id] = .init(at: at, claim: claim, timeZone: calendar.timeZone)
    }

    func considerRhythm(runNow: Bool = false, reply: MindClockReply? = nil) {
        guard !isAdmissionClosed, rhythm.refresh == nil else {
            reply?(.init("held", "The user's day is already refreshing or the runtime is stopping.")); return
        }
        guard mindStarted else { reply?(.init("held", "The mind starts when setup finishes.")); return }
        guard runNow || rhythm.dirty || rhythm.due.map({ $0 <= now() }) == true || rhythm.nightDue.map({ $0 <= now() }) == true else { return }
        rhythm.dirty = false
        rhythm.refresh = Task { [weak self] in
            guard let self else { reply?(.init("unavailable", "The runtime was released.")); return }
            let result = await self.refreshRhythm()
            if let reply { reply(result) } else { await self.beat(.rhythm, result) }
            await self.finishRhythmRefresh()
        }
    }

    private func finishRhythmRefresh() async {
        await senseNight()
        await senseHour()
        rhythm.refresh = nil
        await rescheduleResidualRepairDeadline()
    }

    public func restReading(at: Date) async throws -> JSONValue {
        let completion = try await EngineSleep.lastCompletedNight(dataRoot: dataRoot)
        return try restReading(at: at, completion: completion)
    }

    private func restReading(at: Date, completion: Result<Date?, EngineSleep.NightCursorFailure>) throws -> JSONValue {
        let presence = PersonPresence.read(dataRoot: dataRoot, now: at).transition
        let value = try loadRhythm(.checked)
        let hour = Calendar.current.component(.hour, from: at)
        guard let bin = value.bins.dropFirst(hour).first else { throw CocoaError(.coderReadCorrupt) }
        var fields: [String: JSONValue] = [
            "awayMinutes": presence.flatMap { !$0.here ? .double(max(0, at.timeIntervalSince($0.since)) / 60) : nil } ?? .null,
            "activeShare": bin.observed > 0 ? .double(bin.active / bin.observed) : .null
        ]
        switch completion {
        case .success(let last): fields["hoursSinceNight"] = last.map { .double(max(0, at.timeIntervalSince($0)) / 3600) } ?? .null
        case .failure(let error): fields["nightUnavailable"] = .string(error.localizedDescription)
        }
        return .object(fields)
    }

    public func nextNight() async throws -> JSONValue {
        let at = now()
        let rest = try await restReading(at: at)
        if let failure = rest.objectValue?["nightUnavailable"] {
            return .object(["state": .string("unavailable"), "reason": failure, "rest": rest, "at": .null])
        }
        var fields: [String: JSONValue] = ["state": .string("available"), "rest": rest,
            "at": rhythm.nightDue.map { .double($0.timeIntervalSince1970) } ?? .null]
        if rhythm.nightDue != nil {
            fields["reason"] = .string("The next reading of the night; sleep is my judgment.")
        } else if let presence = PersonPresence.read(dataRoot: dataRoot, now: at).transition {
            fields["reason"] = .string("Waiting for you to step away.")
            if presence.here { fields["hereSince"] = .double(presence.since.timeIntervalSince1970) }
        } else {
            fields["reason"] = .string(await Self.presenceUnknownCause())
        }
        return .object(fields)
    }

    static func presenceUnknownCause() async -> String {
        if MacPersonInput.listening {
            return "I haven't felt your Mac input since NativeAgent started, so I can't tell yet when you're away; no night is due until I can."
        }
        switch await SystemPermissionPreflight.statusAsync(.inputMonitoring) {
        case .granted:
            return "Input Monitoring is on but counts from the next launch: I can't tell when you're away until NativeAgent restarts once."
        case .unknown:
            return "macOS hasn't confirmed Input Monitoring, so I can't tell when you're away. No night is due until I can."
        default:
            return "I can't tell when you're away until Input Monitoring is on: System Settings → Privacy & Security → Input Monitoring, "
                + "or Allow it on Trust's macOS grants. No night is due until then."
        }
    }

    func personTurnAt() throws -> Date? {
        try UserTurnStamp.read(dataRoot).map { Date(timeIntervalSince1970: $0.at) }
    }

    private func senseNight() async {
        rhythm.nightDue = nil
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        let at = now()
        guard let presence = PersonPresence.read(dataRoot: dataRoot, now: at).transition, !presence.here else { return }
        let calendar = Calendar.current
        guard let hour = calendar.dateInterval(of: .hour, for: at) else {
            reportRhythmFailure(CocoaError(.coderReadCorrupt))
            return
        }
        let first = presence.since.addingTimeInterval(30 * 60)
        rhythm.nightDue = first > at ? min(first, hour.end) : hour.end
        let operation = "night.read_completion"
        let completed: Date?
        do {
            completed = try await EngineSleep.lastCompletedNight(dataRoot: dataRoot).get()
        } catch is CancellationError {
            return
        } catch {
            await EngineSleep.oweNight(dataRoot, operation: operation, source: "night_record", cause: error.localizedDescription)
            return
        }
        RepairOwed.settle(dataRoot, operation: operation, evidence: .init(source: "attention.night", id: "read"))
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        do {
            let rest = try restReading(at: at, completion: .success(completed))
            guard at >= first else { return }
            let hours = rest.objectValue?["hoursSinceNight"]?.numberValue(coercingStrings: false, finiteOnly: true)
            if let hours, hours < 48 {
                rhythm.nightDue = min(hour.end, at.addingTimeInterval((48 - hours) * 3600))
            }
            let body = hours == nil || hours.map { $0 >= 48 } == true
            let away = (presence.since.timeIntervalSince1970 / 60).rounded(.down) * 60
            let once = ["night", body ? "body" : "world",
                        String(away), String(hour.start.timeIntervalSince1970)].joined(separator: ":")
            let happening = Happening(body ? .body : .world, subject: "night", door: "sense:night", who: "self",
                words: body ? "My body needs a night." : "The user is away; this is the hour and the rest I have had.",
                once: once,
                shows: try rest.serialize(pretty: false))
            await Attention.post(happening, dataRoot: dataRoot).value
        } catch { reportRhythmFailure(error) }
    }

    private func refreshRhythm() async -> MindClockResult {
        guard !isAdmissionClosed, !Task.isCancelled else { return .init("stopped", "The user's day refresh stopped.") }
        do {
            try refreshRhythmInterval(at: now(), load: .repairing)
            if let stamp = try UserTurnStamp.read(dataRoot), rhythm.value?.lastTurnKey != stamp.key {
                try observeRhythmActivity(.init(at: Date(timeIntervalSince1970: stamp.at), door: stamp.door ?? "chat"))
                rhythm.value?.lastTurnKey = stamp.key
            }
            guard var value = rhythm.value else { return .init("unavailable", "The user's day has no readable rhythm.") }
            let at = now(), calendar = Calendar.current, day = calendar.startOfDay(for: at)
            if rhythm.day != day || rhythm.zone != calendar.timeZone.identifier {
                rhythm.day = day
                rhythm.zone = calendar.timeZone.identifier
                rhythm.dueClaim = value.claims.first { $0.kind == .startsBy }
                rhythm.due = rhythm.dueClaim.flatMap {
                    calendar.date(bySettingHour: $0.to / 60, minute: $0.to % 60, second: 0, of: day)
                }
            } else if rhythm.dueClaim == nil, let claim = value.claims.first(where: { $0.kind == .startsBy }) {
                rhythm.dueClaim = claim
                rhythm.due = calendar.date(bySettingHour: claim.to / 60, minute: claim.to % 60, second: 0, of: day)
            }
            if value.started(on: day) { rhythm.due = nil }
            if let due = rhythm.due, due <= at, let claim = rhythm.dueClaim {
                rhythm.due = nil
                if !value.started(on: day) {
                    try keepRhythmBreak("starts", claim: claim, at: at, calendar: calendar, in: &value)
                }
            }
            try value.save(dataRoot)
            rhythm.value = value
            sourceWakes.clockDirty = true
            var felt = 0
            var firstFailure: (any Error)?
            for (id, pending) in value.pending.sorted(by: { $0.key < $1.key }) {
                guard !isAdmissionClosed, !Task.isCancelled else { break }
                let words = pending.words(person: AgentScreen.names(dataRoot).person)
                let event = CognitiveEvent(id: id, kind: .organismResolutionFelt,
                    subject: .init(type: "person_rhythm", id: id, label: "the person's day"),
                    sourceClass: .observed, occurredAt: pending.at, summary: words, importance: 0.6,
                    metadata: ["feltValence": .double(0), "feltArousal": .double(0.2), "resolutionKind": .string("rhythm")])
                do {
                    guard let didFeel = try await substrate.feelRhythmBreak(event) else { continue }
                    if didFeel {
                        felt += 1
                        scheduleDirtyMicrocycle(reason: "rhythm_break")
                    }
                    rhythm.value?.pending.removeValue(forKey: id)
                } catch {
                    if firstFailure == nil { firstFailure = error }
                }
            }
            if let current = rhythm.value, current != value { try current.save(dataRoot) }
            if isAdmissionClosed || Task.isCancelled {
                return .init("stopped", "The user's day stopped; remaining rhythm breaks stay pending.")
            }
            if let firstFailure { throw firstFailure }
            RepairOwed.settle(dataRoot, operation: "mind.rhythm",
                             evidence: .init(source: PersonRhythm.path(dataRoot).path, id: "\(at.timeIntervalSince1970)"))
            return .init("refreshed",
                """
                    The user's real awake and activity history was kept; \(felt) care-admitted rhythm breaks felt, \(value.pending.count) considered. \
                    No thought was opened.
                    """, fields: [
                "felt": .int(Int64(felt)), "considered": .int(Int64(value.pending.count)),
                "path": .string(PersonRhythm.path(dataRoot).path)
            ], yield: felt)
        } catch { reportRhythmFailure(error); return .init("unavailable", error.localizedDescription) }
    }

    private func reportRhythmFailure(_ error: Error) {
        ModuleLog(category: "Cognition")("The user's day could not be kept: %@", error.localizedDescription)
        RepairOwed.owe(dataRoot, id: "rhythm", kind: .run, operation: "mind.rhythm", owner: "The person's day",
                      words: error.localizedDescription,
                      nextCall: ToolFailureError.call("app", ["action": .string("mind.rhythm")]),
                      tap: "Run mind.rhythm to rebuild the user's day from verified activity.")
    }

    func settleRhythmForSleep() {
        guard rhythm.value != nil else { return }
        let at = now()
        do {
            var value = try loadRhythm(.repairing)
            if let since = rhythm.awakeSince { value.observed(from: since, to: at, present: rhythm.present) }
            try value.recompute(at: at)
            try value.save(dataRoot)
            rhythm.value = value
        } catch { reportRhythmFailure(error) }
        rhythm.awakeSince = nil
    }
}
