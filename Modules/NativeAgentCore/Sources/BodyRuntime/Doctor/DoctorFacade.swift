import MindCore
import PersistenceCore
import Foundation
import NativeAgentCore
import Observation
import SenseCore
import NativeAgentShared
import DeskCore
import ProviderRouting
// Blueprint: | `DoctorFacade.swift` | Shared report availability, route health, liveness and checked publication |

@MainActor
@Observable
public final class DoctorFacade {
    public enum RunOutcome: Equatable {
        case unavailable(String)
        case completed(status: String, failingChecks: [CheckResult])
    }

    public nonisolated let dataRoot: URL
    private nonisolated let launchedAt: Date

    @ObservationIgnored var diagnosticsDidChange: (@MainActor () -> Void)?

    public private(set) var activityEvents: [ActivityEvent] = []
    public private(set) var activityRefresh: PanelRefreshStatus?
    public private(set) var productionExports: [ProductionExport] = []
    public private(set) var productionExportRefresh: PanelRefreshStatus?
    public internal(set) var productionExportWork: (support: Bool, startedAt: Date)?
    public internal(set) var productionExportFailure: (support: Bool, detail: String)?
    @ObservationIgnored var capabilitiesDidChange: (@MainActor @Sendable () async -> Void)?
    @ObservationIgnored private let activityRead = LatestRead()
    @ObservationIgnored private let productionExportsRead = LatestRead()

    public var report: DoctorReport? { didSet { diagnosticsDidChange?() } }
    @ObservationIgnored public let reportRead = LatestRead()
    public var isRunning = false
    @ObservationIgnored var includesFirstTurn = false
    public var runStartedAt: Date?
    public var reportCompletedAt: Date?
    public private(set) var latestRunFailure: String?
    public var reportAvailabilityIssue: String? {
        if isRunning { return "A Doctor run is in progress; retained checks are not current until it finishes." }
        return latestRunFailure
    }
    public var health: RuntimeHealth?
    @ObservationIgnored private let healthRead = LatestRead()

    public func refreshHealth() async {
        _ = await healthRead.read({ Result { try readHealth() } }, publish: { result in
            switch result {
            case .success(let value): health = value
            case .failure(let error):
                health = nil
                nativeLog("Doctor health unavailable: %@", error.localizedDescription)
            }
            diagnosticsDidChange?()
        })
    }
    public var watchdog: WatchdogStatus?
    @ObservationIgnored private let watchdogRead = LatestRead()

    @discardableResult
    public func refreshWatchdog(manager: BackgroundLoopLifetimes = .shared) async -> WatchdogStatus {
        await watchdogRead.read({ await readWatchdog(manager: manager) }, publish: { watchdog = $0; diagnosticsDidChange?() })
    }
    private(set) var loopHealth: (aggregate: CheckResult, verdicts: [LoopHealthVerdict])? { didSet { diagnosticsDidChange?() } }
    @ObservationIgnored private let loopHealthRead = LatestRead()

    func readLoopHealth(
        _ measure: @Sendable () async -> (aggregate: CheckResult, details: [CheckResult], verdicts: [LoopHealthVerdict])
    ) async -> (aggregate: CheckResult, details: [CheckResult]) {
        let reading = await loopHealthRead.read({ await measure() }, publish: { loopHealth = ($0.aggregate, $0.verdicts) })
        return (reading.aggregate, reading.details)
    }

    public func refreshActivity() async throws {
        let result: Result<[ActivityEvent], Error> = await activityRead.read({
            do { return .success(try await RuntimeReadouts.getActivity(root: dataRoot)) }
            catch { return .failure(error) }
        }, publish: { result in
            switch result {
            case .success(let events):
                activityEvents = events
                activityRefresh = PanelRefreshStatus(lastAttemptAt: Date(), lastSuccessAt: Date(), failedEndpoints: [])
            case .failure:
                activityRefresh = PanelRefreshStatus(lastAttemptAt: Date(), lastSuccessAt: activityRefresh?.lastSuccessAt, failedEndpoints: ["activity"])
            }
            diagnosticsDidChange?()
        })
        _ = try result.get()
    }

    public func recordProductionExports(_ verified: [ProductionExport]) async {
        productionExportsRead.write {
            productionExports = verified
            let now = Date()
            productionExportRefresh = PanelRefreshStatus(lastAttemptAt: now, lastSuccessAt: now, failedEndpoints: [])
        }
        await capabilitiesDidChange?()
    }

    public func refreshHardening() async -> [(endpoint: String, label: String, error: Error)] {
        let endpoint = "production exports"
        let result: Result<[ProductionExport], Error> = await productionExportsRead.read({
            do { return .success(try await ProductionExport.list(dataRoot: dataRoot)) }
            catch { return .failure(error) }
        }, publish: { result in
            switch result {
            case .success(let exports):
                productionExports = exports
                productionExportRefresh = PanelRefreshStatus(lastAttemptAt: Date(), lastSuccessAt: Date(), failedEndpoints: [])
            case .failure:
                productionExportRefresh = PanelRefreshStatus(lastAttemptAt: Date(),
                    lastSuccessAt: productionExportRefresh?.lastSuccessAt, failedEndpoints: [endpoint])
            }
        })
        await capabilitiesDidChange?()
        if case .failure(let error) = result { return [(endpoint, "getProductionExports", error)] }
        return []
    }

    public nonisolated init(dataRoot: URL, launchedAt: Date) {
        self.dataRoot = dataRoot
        self.launchedAt = launchedAt
    }

    public func admitRun() -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        runStartedAt = Date()
        diagnosticsDidChange?()
        return true
    }

    public func finishRun(_ finished: DoctorReport?, failure: String? = nil) {
        reportRead.write {
        if let finished { report = finished }
        let completed = finished != nil && failure == nil
        reportCompletedAt = completed ? Date() : nil
        latestRunFailure = !completed
            ? "The latest Doctor run did not complete. \(failure ?? "Run health checks again to obtain a current report.")"
            : nil
        }
        isRunning = false
        runStartedAt = nil
        diagnosticsDidChange?()
        finishFirstTurnRefresh(saved: finished != nil && failure == nil)
    }

    public var findingItems: [String] {
        guard reportAvailabilityIssue == nil, let checks = report?.checks else { return [] }
        var owners: [String: Set<String>] = [:]
        for check in checks {
            for key in [check.id, check.checkID, check.title] {
                owners[key.lowercased(), default: []].insert(check.id)
            }
        }
        return checks.compactMap { check in
            let title = check.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty, title == check.title, owners[title.lowercased()]?.count == 1,
               title.rangeOfCharacter(from: .controlCharacters) == nil, NativeAppSecretRedactor.redactText(title) == title {
                return "doctor:" + title
            }
            guard !check.id.isEmpty, check.id.rangeOfCharacter(from: .controlCharacters) == nil,
                  NativeAppSecretRedactor.redactText(check.id) == check.id else { return nil }
            return "doctor:" + check.id
        }
    }

    private func focusedCheck(_ selector: String, in report: DoctorReport) -> JSONValue {
        let name = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = report.checks.filter { $0.id == name }
        let matches = exact.isEmpty ? report.checks.filter {
            $0.checkID.caseInsensitiveCompare(name) == .orderedSame || $0.title.caseInsensitiveCompare(name) == .orderedSame
        } : exact
        guard !name.isEmpty, let check = matches.first else {
            return AppToolExecutor.failure("doctor_check_not_found", "No retained Doctor check has that ID or title.")
        }
        guard matches.count == 1 else {
            return AppToolExecutor.failure("ambiguous_doctor_check", "More than one Doctor check matches. Use its exact retained ID.")
        }
        let issue = reportAvailabilityIssue
        let detail = NativeAppSecretRedactor.redactText(check.detail)
        return .object([
            "status": .string(issue == nil ? "ok" : "unavailable"),
            "report_availability": .string(issue == nil ? "current" : isRunning ? "running" : "unavailable"),
            "report_issue": issue.map { .string(boundedDoctorDetail(NativeAppSecretRedactor.redactText($0))) } ?? .null,
            "report_completed_at": reportCompletedAt.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null,
            "check": .object([
                "id": .string(check.id), "check_id": .string(check.checkID),
                "title": .string(NativeAppSecretRedactor.redactText(check.title)), "status": .string(check.status),
                "detail": .string(detail.count <= 1200 ? detail : String(detail.prefix(597)) + " … " + String(detail.suffix(600))),
            ]),
        ])
    }

    public func toolStatusEnvelope(repair: Bool = false, reading selector: String? = nil, turn: Turn) async throws -> JSONValue {
        guard let report else {
            if let latestRunFailure, !isRunning {
                return AppToolExecutor.failure("doctor_unavailable", selector == nil ? latestRunFailure
                    : boundedDoctorDetail(NativeAppSecretRedactor.redactText(latestRunFailure)))
            }
            return AppToolExecutor.failure(isRunning ? "doctor_running" : "doctor_not_run", isRunning
                ? "A Doctor run is in progress and this launch has no report yet; read this page again when it finishes."
                : "No Doctor report yet. Run doctor.run, then read this page.")
        }
        if let selector {
            let finding = focusedCheck(selector, in: report)
            guard case .object(var fields) = finding,
                  fields["check"]?.objectValue?["id"] == .string(DoctorLoopRecovery.checkPrefix + OffDiskBackupRunner.id)
            else { return finding }
            fields["backup_now"] = await OffDiskBackupRunner.currentReading(dataRoot: dataRoot)
            return .object(fields)
        }
        let completedAt = reportCompletedAt
        let runningSince = runStartedAt
        let reportIssue = reportAvailabilityIssue
        let surface = turn.runtime?.surface ?? turn.envelope?.surface ?? "chat"
        let router = ProviderRouter(dataRoot: dataRoot)
        let activeProviderID: String?
        let activeProvider: ProviderInfo?
        let routeIssue: JSONValue?
        do {
            let snapshot = try await router.checkedProviderSnapshot()
            let providers = try ProvidersFacade.connections(from: snapshot)
            activeProviderID = turn.runtime?.providerID ?? turn.admission?.provider
                ?? ProviderRoutingSurfaceLookup.value(snapshot.routing.activeProviders, surface)
            activeProvider = activeProviderID.flatMap { providerID in
                providers.first(where: { $0.provider_id == providerID })
            }
            routeIssue = nil
        } catch {
            activeProviderID = nil
            activeProvider = nil
            routeIssue = .object([
                "status": .string("unavailable"),
                "source": .string(dataRoot.appendingPathComponent("providers").path),
                "surface": .string(surface),
                "detail": .string(NativeAppSecretRedactor.redactText(boundedDoctorDetail(error.localizedDescription))),
            ])
        }
        let executableRepairs = DoctorSafeRepairPolicy.executableCoreIDs(for: report.checks)
        let checks = (report.checks.filter { DoctorSafeRepairPolicy.isAdverse($0.status) }
            + report.checks.filter { !DoctorSafeRepairPolicy.isAdverse($0.status) }).map { check in
            let repairAvailable = executableRepairs.contains(check.id)
                || (check.repair_available == true
                    && DoctorSafeRepairPolicy.isAdverse(check.status))
            let remedy = check.remedy
            var row: [String: JSONValue] = [
                "id": .string(check.id),
                "check_id": .string(check.checkID),
                "title": .string(check.title),
                "status": .string(check.status),
                "detail": .string(NativeAppSecretRedactor.redactText(boundedDoctorDetail(check.detail))),
                "repair_available": .bool(repairAvailable),
                "remedy": remedy ?? .null,
                "repair_face": .string(NativeAppSecretRedactor.redactText(check.repairFace)),
            ]
            if let harm = check.harm {
                row["harm"] = .string(NativeAppSecretRedactor.redactText(boundedDoctorDetail(harm)))
            }
            if check.repairExperience != nil || remedy != nil {
                row["owner"] = check.repairOwner.map(JSONValue.string) ?? .null
            }
            if let action = check.recoveryAction() {
                row["human_action"] = .string(NativeAppSecretRedactor.redactText(boundedDoctorDetail(action)))
            }
            if let receipt = check.receipt?.trimmingCharacters(in: .whitespacesAndNewlines),
               !receipt.isEmpty {
                row["receipt"] = .string(NativeAppSecretRedactor.redactText(boundedDoctorDetail(receipt)))
            }
            return JSONValue.object(row)
        }
        let pathIDs: Set<String> = ["live.providers", "live.memory", "prompt_prefix_health", "live.bridges"]
        let pathChecks = report.checks.filter { check in
            guard pathIDs.contains(check.checkID) else { return false }
            if check.checkID == "live.providers", check.status.lowercased() == "warn",
               activeProvider?.auth_status.eligible == true, let activeProviderID,
               let source = check.source, source.hasPrefix("Providers accounts: ") {
                let accounts = source.dropFirst("Providers accounts: ".count)
                    .components(separatedBy: ", ").filter { !$0.isEmpty }
                if !accounts.isEmpty, !accounts.contains(activeProviderID) { return false }
            }
            return true
        }
        var envelope: [String: JSONValue] = [
            "status": .string(reportIssue != nil || routeIssue != nil ? "unavailable" : repair ? report.status : "ok"),
            "report_status": .string(report.status),
            "report_availability": .string(reportIssue == nil ? "current" : runningSince != nil ? "running" : "unavailable"),
            "report_issue": reportIssue.map(JSONValue.string) ?? .null,
            "report_completed_at": completedAt.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null,
            "active_path_status": .string(reportIssue == nil && routeIssue == nil
                ? DoctorReadout.doctorRollup(pathChecks.map(\.status)) : "unavailable"),
            "active_path_check_ids": .array(pathChecks.map { .string($0.id) }),
            "active_provider_id": activeProviderID.map(JSONValue.string) ?? .null,
            "active_provider_status": .string(routeIssue == nil ? activeProvider?.auth_status.state ?? "unknown" : "unavailable"),
            "current_route_issue": routeIssue ?? .null,
            "status_scope_note": .string("""
                status is ok when this read has a completed latest run and readable current routing, and after a repair it rolls up every \
                check; report_status rolls up every retained check; active_path_status covers the checks a chat turn here depends on \
                (active_path_check_ids). Off and not needed are non-fault \
                states; unmeasured and unknown checks cannot establish health.
                """),
            "repaired": .bool(report.repaired),
            "check_count": .int(Int64(checks.count)),
            "checks": .array(checks),
        ]
        envelope["backup_now"] = await OffDiskBackupRunner.currentReading(dataRoot: dataRoot)
        if let runningSince {
            envelope["run_in_progress"] = .string("""
                A Doctor run started at \(NativeTimestampFormat.plainZulu(runningSince)) is in progress; this report is from before it and is not \
                current until it finishes.
                """)
        }
        if activeProvider?.auth_status.eligible == false, let activeProviderID {
            let target = InlineInteractionRegistry.canonicalProviderID(activeProviderID)
            envelope["next"] = .string("raise request_interaction kind=api_key target=\(target)")
        }
        return .object(envelope)
    }

    private func boundedDoctorDetail(_ detail: String, limit: Int = 600) -> String {
        guard detail.count > limit else { return detail }
        let ellipsis = "…"
        let head = detail.prefix(limit - ellipsis.count)
        if let boundary = head.lastIndex(where: { $0 == " " || $0.isNewline }),
           head.distance(from: head.startIndex, to: boundary) > head.count / 2 {
            let trimmed = head[..<boundary]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed + ellipsis }
        }
        return String(head) + ellipsis
    }

    public func readHealth() throws -> RuntimeHealth {
        let issue = reportAvailabilityIssue ?? (reportCompletedAt == nil || report == nil
            ? "Doctor health has not been measured; run health checks for a current report." : nil)
        let status = issue == nil ? report?.status ?? "unmeasured" : "unavailable"
        return RuntimeHealth(
            ok: status == "ok", reachable: true, doctorStatus: status, doctorIssue: issue,
            app: "NativeAgent",
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
            dataDir: dataRoot.path,
            launchedAt: launchedAt
        )
    }

    public nonisolated func readWatchdog(manager backgroundLoopsManager: BackgroundLoopLifetimes = .shared) async -> WatchdogStatus {
        let loopStatuses = await backgroundLoopsManager.status()
        let running = await backgroundLoopsManager.isRunning()
        let uptime = await backgroundLoopsManager.uptimeSeconds()
        let loopHealth: CheckResult
        do {
            loopHealth = DoctorLoopHealth.doctorCheck(
                observations: loopStatuses,
                recentFailureDates: try await DoctorLoopHealth.recentFailureDates(dataRoot: dataRoot),
                now: Date())
        } catch {
            loopHealth = CheckResult(source: "Loop failure details",
                id: "background_loops", title: "Background loops", status: "fail",
                detail: "Loop failure history is unavailable: \(error.localizedDescription)")
        }
        let adverse = DoctorSafeRepairPolicy.isAdverse(loopHealth.status)
        let lifecycleStatus = running ? (adverse ? "degraded" : loopHealth.status) : "stopped"
        let newestRun = loopStatuses.compactMap(\.lastRun).max()
        let lastActivity: JSONValue? = newestRun.map { lastRun in
            .object([
                "id": .string("background-loops-watchdog-\(Int64(lastRun.timeIntervalSince1970))"),
                "kind": .string("background_loops"),
                "title": .string("Swift background loop tick"),
                "detail": .string("Latest registered loop tick."),
                "status": .string(lifecycleStatus),
                "createdAt": .string(ManifestSigner.isoTimestamp(lastRun)),
            ])
        }
        let loops: JSONValue = .array(loopStatuses.sorted { $0.name < $1.name }.map { loop in
            .object([
                "name": .string(loop.name),
                "lastRunAt": loop.lastRun.map { .string(ManifestSigner.isoTimestamp($0)) } ?? .null,
                "nextRunAt": loop.nextRun.map { .string(ManifestSigner.isoTimestamp($0)) } ?? .null,
                "runCount": .int(Int64(loop.runCount)),
                "lastError": loop.lastError.map { .string($0) } ?? .null,
                "running": .bool(loop.running),
                "executing": .bool(loop.executing),
            ])
        })
        return WatchdogStatus(
            uptimeSeconds: uptime,
            runtimeLifecycleStatus: lifecycleStatus,
            runtimeLifecycleDetail: running
                ? (loopHealth.status == "ok" ? "Swift background loops are running in NativeAgent.app." : loopHealth.detail)
                : "Swift background loops are not running.",
            lastActivity: lastActivity,
            repairAvailable: loopStatuses.contains { $0.lastError != nil },
            extras: .object([
                "backend": .string("swift"),
                "source": .string("app_background_loops_manager"),
                "loopCount": .int(Int64(loopStatuses.count)),
                "running": .bool(running),
                "loops": loops,
            ])
        )
    }
}

public struct DoctorReport: Codable, Equatable, Sendable {
    public var status: String
    public var repaired: Bool
    public var checks: [CheckResult]
    public init(status: String, repaired: Bool, checks: [CheckResult]) {
        self.status = status
        self.repaired = repaired
        self.checks = checks
    }

}

extension WatchdogStatus {
    public var runtimeBadgeStatus: String {
        switch runtimeLifecycleStatus {
        case "ok": return "ok"
        case "stopped", "degraded": return "warn"
        case "off", "not needed": return runtimeLifecycleStatus
        case "unmeasured": return "info"
        default: return "error"
        }
    }
}

extension DoctorFacade {
    public nonisolated static func repairCompletionMessage(report: DoctorReport) -> String {
        let remaining = report.checks.filter { DoctorSafeRepairPolicy.isAdverse($0.status) }.count
        if report.repaired {
            return remaining == 0
                ? "Repair applied safe fixes."
                : "Repair applied safe fixes, but \(remaining) issue\(remaining == 1 ? " remains" : "s remain")."
        }
        return remaining == 0
            ? "Repair finished; no changes were needed."
            : "Repair finished, but no safe fixes were applied."
    }
}
