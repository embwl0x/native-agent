import SenseCore
import Foundation
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `DiagnosticsPacket.swift` | Diagnostics' packet for `native-diagnostics`: measured verdicts and row keys, what the app's other owners say is wrong, each action calling its Doctor verb |

extension NativeAgentEngine {
    static func runCause(_ run: RunRecord) -> String? {
        var words = run.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if words.isEmpty, let data = run.output?.data(using: .utf8),
           let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let reason = report["reason"] as? String {
            words = reason.replacingOccurrences(of: "_", with: " ")
        }
        if let open = words.range(of: "(\""), words[..<open.lowerBound].allSatisfy({ $0.isLetter || $0.isNumber }) {
            words = String(words[open.upperBound...]).replacingOccurrences(of: "\\'", with: "'")
            if words.hasSuffix("\")") { words.removeLast(2) }
        }
        if !words.contains(" ") { words = words.replacingOccurrences(of: "_", with: " ") }
        guard let line = words.split(whereSeparator: \.isNewline).first, !line.isEmpty else { return nil }
        let sentence = line.range(of: ": ").map { line[..<$0.lowerBound] } ?? line[...]
        return String((sentence.count >= 24 ? sentence : line[...]).prefix(160))
    }

    @concurrent func diagnosticsPacket() async throws -> PartFaces.Packet {
        let epoch = UInt64(Date().timeIntervalSince1970 * 1000)
        let (doctor, runs, transcripts) = await MainActor.run {
            let doctor = self.doctor, runs = self.runs
            return ((isRunning: doctor.isRunning, report: doctor.report, reportAvailabilityIssue: doctor.reportAvailabilityIssue,
                     loopHealth: doctor.loopHealth, watchdog: doctor.watchdog, health: doctor.health, activityEvents: doctor.activityEvents,
                     activityRefresh: doctor.activityRefresh, runStartedAt: doctor.runStartedAt, latestRunFailure: doctor.latestRunFailure,
                     reportCompletedAt: doctor.reportCompletedAt),
                    (rows: runs.rows, readSucceeded: runs.readSucceeded),
                    (sessions: self.transcripts.sessions, loaded: self.transcripts.hasLoadedSessionIndex,
                     sessionIndexError: self.transcripts.sessionIndexError))
        }
        var keys: [String: JSONValue] = [:]
        if !doctor.isRunning {
            let actions = ["doctor.run", "doctor.repair", "doctor.support_report"].map { PageKeyAction.calls($0, $0).json }
            keys["doctor"] = .object(["actions": .array(actions)])
        }
        var checks: JSONValue = .null
        if let report = doctor.report {
            var rows: [JSONValue] = []
            for check in report.checks {
                let repairable = doctor.reportAvailabilityIssue == nil && check.repair_available == true && DoctorSafeRepairPolicy.isAdverse(check.status)
                var key: [String: JSONValue] = [:]
                if let open = DiagnosticsFacts.ownerPage(check) { key["open"] = .string(open) }
                if repairable {
                    key["actions"] = .array([PageKeyAction.calls("doctor.repair", "doctor.repair", ["check_id": .string(check.id)]).json])
                }
                if !key.isEmpty { keys[check.id] = .object(key) }
                rows.append(.object(DiagnosticsFacts.verdict(check.status).merging([
                    "id": .string(check.id), "checkID": .string(check.id), "title": .string(check.title), "detail": .string(check.detail),
                    "adverse": .bool(DoctorSafeRepairPolicy.isAdverse(check.status)), "harm": faceText(check.harm),
                    "recovery": faceText(check.recoveryAction()), "receipt": faceText(check.receipt),
                ]) { $1 }))
            }
            checks = .array(rows)
        }
        let loops: [JSONValue] = (doctor.loopHealth?.verdicts ?? []).map { verdict in
            .object(DiagnosticsFacts.verdict(verdict.level.statusText).merging([
                "loopId": .string(verdict.loopId), "name": .string(DoctorPlainCopy.friendlyLoopName(verdict.loopId)), "detail": .string(verdict.detail),
                "fault": .bool(verdict.level.isFault), "ok": .bool(verdict.level == .ok),
            ]) { $1 })
        }
        let backgroundCheck: JSONValue = doctor.loopHealth.map { reading in
            .object(DiagnosticsFacts.verdict(reading.aggregate.status).merging([
                "id": .string(reading.aggregate.id), "title": .string(reading.aggregate.title), "detail": .string(reading.aggregate.detail),
            ]) { $1 })
        } ?? .null
        var watchdog: JSONValue = .null
        if let status = doctor.watchdog {
            let badge = status.runtimeBadgeStatus
            watchdog = .object(["status": .string(status.runtimeLifecycleStatus), "detail": .string(status.runtimeLifecycleDetail),
                "badge": .string(badge), "badgeBucket": .string(DoctorPlainCopy.bucket(for: badge))])
        }
        var mac: JSONValue = .null
        if let health = doctor.health {
            mac = .object(["version": .string(health.version), "dataDir": .string(UserDisplayFormatters.tildifyPath(health.dataDir)),
                "startedAt": DiagnosticsFacts.stamp(health.launchedAt)])
        }
        var recentRuns: [JSONValue] = []
        for run in runs.rows.prefix(15) {
            keys[run.id] = .object(["open": .string("page:diagnostics/" + run.id)])
            let cause = ["succeeded", "completed"].contains(run.status.lowercased()) ? nil : Self.runCause(run)
            recentRuns.append(.object(["id": .string(run.id), "kind": .string(run.kind), "status": .string(run.status),
                "name": .string(RunKindVocabulary.displayName(run.kind)), "cause": faceText(cause),
                "model": faceText(run.model), "durationSeconds": run.durationSeconds.map(JSONValue.double) ?? .null,
                "createdAt": .string(run.createdAt), "timeReadable": .bool(UserDisplayFormatters.parseISOTimestamp(run.createdAt) != nil)]))
        }
        let steps = await DiagnosticsFacts.steps(dataRoot), awake = await BodyAwake.shared.standing
        let tail: [JSONValue] = doctor.activityEvents.suffix(8).map { event in
            .object(DiagnosticsFacts.verdict(event.status).merging([
                "id": .string(event.id), "title": .string(event.title), "detail": faceText(event.detail),
                "createdAt": .string(event.createdAt), "timeReadable": .bool(UserDisplayFormatters.parseISOTimestamp(event.createdAt) != nil),
            ]) { $1 })
        }
        let refresh = doctor.activityRefresh
        let elsewhere = await Faults.now(dataRoot, except: [.doctor])
        let todayIssues = await today.diagnosticRows
        for fault in elsewhere.faults { if let page = fault.page { keys[fault.id] = .object(["open": .string(page)]) } }
        let facts: [String: JSONValue] = [
            "doctor": .object([
                "running": .bool(doctor.isRunning), "runStartedAt": DiagnosticsFacts.stamp(doctor.runStartedAt),
                "runFailure": faceText(doctor.latestRunFailure), "reportIssue": faceText(doctor.reportAvailabilityIssue),
                "completedAt": DiagnosticsFacts.stamp(doctor.reportCompletedAt), "checks": checks,
            ]),
            "faults": .array(elsewhere.faults.map(\.row) + todayIssues), "faultsUnread": .object(elsewhere.unread.mapValues(JSONValue.string)),
            "loops": .array(loops), "backgroundCheck": backgroundCheck, "watchdog": watchdog, "mac": mac,
            "runs": .object(["read": runs.readSucceeded.map(JSONValue.bool) ?? .null, "count": .int(Int64(runs.rows.count)),
                             "recent": .array(recentRuns)]),
            "sessions": .object(["count": transcripts.loaded && transcripts.sessionIndexError == nil
                ? .int(Int64(transcripts.sessions.count)) : .null, "error": faceText(transcripts.sessionIndexError)]),
            "steps": steps,
            "plans": .array(PlanUse.standing(at: dataRoot).map { use in
                .object(["id": .string(use.provider), "name": .string(use.name), "words": .string(use.words),
                         "balance": faceText(use.balance)])
            }),
            "awake": .object(["for": faceText(awake.hold?.words), "since": DiagnosticsFacts.stamp(awake.since),
                "changes": .array(awake.changes.map { .object(["at": DiagnosticsFacts.stamp($0.at), "words": .string($0.words)]) })]),
            "activity": .object(["refreshed": .bool(refresh != nil), "failed": .bool(refresh?.failedEndpoints.contains("activity") == true),
                                 "tail": .array(tail)]),
            "keys": .object(keys),
        ]
        return .init(facts: .object(facts), epoch: epoch)
    }

    @MainActor public func bindDiagnosticsFace() {
        let changed: @MainActor () -> Void = { [weak self] in
            Task { @MainActor [weak self] in await self?.pages.changed(page: "diagnostics") }
        }
        doctor.diagnosticsDidChange = changed
        runs.diagnosticsDidChange = changed
    }
}

private enum DiagnosticsFacts {
    static func ownerPage(_ check: CheckResult) -> String? {
        switch check.id {
        case "live.providers", "oauth_token_expiry": return "page:providers"
        case "live.telegram": return "page:connectors/telegram"
        case "status.desk_attention": return "page:desk"
        default: return nil
        }
    }

    static func verdict(_ status: String) -> [String: JSONValue] {
        ["status": .string(status), "bucket": .string(DoctorPlainCopy.bucket(for: status))]
    }

    static func steps(_ dataRoot: URL) async -> JSONValue {
        func counts(_ value: TurnTraceThinkingReader.Counts) -> JSONValue {
            .object(["calls": .int(Int64(value.calls)), "turns": .int(Int64(value.turns))])
        }
        do {
            let read = try await TurnTraceThinkingReader.shared.read(dataRoot: dataRoot, now: Date())
            return .object(["today": counts(read.today), "week": counts(read.week), "unread": .null])
        } catch {
            return .object(["today": .null, "week": .null, "unread": .string(error.localizedDescription)])
        }
    }

    static func stamp(_ date: Date?) -> JSONValue { date.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null }
}
