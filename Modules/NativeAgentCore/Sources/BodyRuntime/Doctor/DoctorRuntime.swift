import Foundation
import NativeAgentCore
import SenseCore
import Synchronization
import NativeAgentShared
import MacNerves
// Blueprint: | `DoctorRuntime.swift` | Frozen repair admission, cancellation and rechecks |

public protocol EngineDoctorPlatformPort: Sendable {
    var doctorEngine: NativeAgentEngine { get }
    var doctorManager: SenseCore.BackgroundLoopLifetimes { get }
    func doctorRestartLoop(id: String) async -> LoopRestartOutcome
    func doctorRepairPhoneSync() async -> DoctorRepairAttempt?
    func doctorStartBridge(name: String, settled: AsyncStream<String>.Continuation) async
    func doctorInspectorRepair(for check: CheckResult) async -> DoctorExecutableRepair?
    func doctorBridgeSnapshots() async -> [DoctorBridgeSnapshot]
    func doctorInspectorCheck() async -> CheckResult
}

private let doctorRepairInFlight = Mutex(false)

public struct DoctorRuntime<Port: EngineDoctorPlatformPort>: Sendable {
    let port: Port
    public let dataRoot: URL
    let turn: Turn?

    public init(dataRoot: URL, port: Port, turn: Turn? = nil) {
        self.dataRoot = dataRoot
        self.port = port
        self.turn = turn
    }

    public func runDoctor(repair: Bool = false, repairScope: DoctorRepairScope = .automatic,
                          checks suppliedChecks: DoctorChecks? = nil, checkID: String? = nil) async throws -> DoctorReport {
        let ownsRepair = repair && doctorRepairInFlight.withLock { running in
            guard !running else { return false }
            running = true
            return true
        }
        if repair && !ownsRepair {
            throw ToolFailureError("A Doctor repair is already running. This repair request did not run; read its report when it finishes.",
                effects: .none)
        }
        defer { if ownsRepair { doctorRepairInFlight.withLock { $0 = false } } }
        let impl = suppliedChecks ?? makeDoctorChecks(root: dataRoot)
        var checks = await impl.runAll()
        try Task.checkCancellation()
        checks += await liveDoctorCoverageReadings(probeSearch: true, includeCognition: true, refreshContacts: true)
        try Task.checkCancellation()
        if suppliedChecks != nil, await DoctorFacade.includePendingFirstTurn(dataRoot: dataRoot) {
            for reading in await impl.run(onlyTurnEvidence: true) {
                if let index = checks.firstIndex(where: { $0.id == reading.id }) { checks[index] = reading }
            }
            try Task.checkCancellation()
        }
        if let checkID, checkID != "status.desk_attention", !checks.contains(where: { $0.id == checkID }) {
            throw ToolFailureError("No Doctor check has id \(checkID). Nothing was repaired.",
                argumentPath: "check_id", accepted: "A check id from doctor.run.", effects: .none)
        }
        var liveRepairs: [String: DoctorExecutableRepair] = [:]
        for check in checks where (check.id.hasPrefix("live.") || check.id == "icloud_bridge_state") && DoctorSafeRepairPolicy.isAdverse(check.status)
            && (ownsRepair || !check.id.hasPrefix("live.cognition.")) {
            if let action = await self.doctorLiveRepair(for: check, scope: ownsRepair ? repairScope : .button),
               action.checkID == check.id {
                liveRepairs[check.id] = action
            }
        }
        defer {
            for row in checks where row.receipt != nil && row.repairApplied != nil && row.id != "status.desk_attention" {
                nativeLog("[Doctor repair] %@: %@; recheck=%@", row.id, row.receipt ?? "", row.status)
            }
        }
        do {
            if ownsRepair {
                let ids = DoctorSafeRepairPolicy.checkIDs(for: checks, executableLiveIDs: Set(liveRepairs.keys), scope: repairScope)
                try await repairChecks(ids.filter { checkID == nil || checkID == $0 }, in: &checks, live: liveRepairs, core: impl, scope: repairScope)
            }
            let executable = DoctorSafeRepairPolicy.executableCoreIDs(for: checks)
            for index in checks.indices {
                try Task.checkCancellation()
                let row = checks[index]
                var liveAvailable = false
                if row.id.hasPrefix("live.") || row.id == "icloud_bridge_state", DoctorSafeRepairPolicy.isAdverse(row.status) {
                    if ownsRepair {
                        liveAvailable = await self.doctorLiveRepair(for: row, scope: .button)?.checkID == row.id
                    } else {
                        liveAvailable = liveRepairs[row.id] != nil || row.repair_available == true
                    }
                }
                checks[index] = row.settled(liveAvailable: liveAvailable, coreAvailable: executable.contains(row.id))
            }
            try Task.checkCancellation()
            let status = try await DoctorFacade.statusChecks(dataRoot: dataRoot,
                repairDesk: ownsRepair && repairScope == .button && (checkID == nil || checkID == "status.desk_attention"),
                stuckReason: DeskPageContent.stuckReason, safeDetail: Self.safeDetail)
            checks += status.checks
            try Task.checkCancellation()
            _ = await MaintenanceBackgroundWork(port: EngineBackgroundWorkPort()).fileDoctorAsk(dataRoot: dataRoot, rows: checks)
            try Task.checkCancellation()
            return DoctorReport(status: DoctorReadout.doctorRollup(checks.map(\.status)),
                repaired: checks.contains { $0.repairApplied == true }, checks: checks)
        } catch is CancellationError where checks.contains(where: { $0.repairApplied == true }) {
            return DoctorReport(status: "unmeasured", repaired: true, checks: checks, interrupted: true)
        }
    }

    private func repairChecks(_ ids: [String], in checks: inout [CheckResult], live: [String: DoctorExecutableRepair],
                              core: DoctorChecks, scope: DoctorRepairScope) async throws {
        var loops = false
        for id in ids {
            try Task.checkCancellation()
            guard let index = checks.firstIndex(where: { $0.id == id }) else { continue }
            let attempt: DoctorRepairAttempt
            var verified: CheckResult?
            if let action = live[id] {
                do { attempt = try await action.run() }
                catch is CancellationError { throw CancellationError() }
                catch { attempt = .unverified("Repair failed: \(error.localizedDescription)") }
            } else if let result = await core.runCheck(id: id, repair: true, scope: scope) {
                let receipt = result.receipt ?? (id == "oauth_token_expiry"
                    ? result.detail : result.repair ?? "Repair attempted; no completion receipt returned.")
                attempt = result.repairApplied == true ? .completed(receipt) : .unverified(receipt)
                if id == "oauth_token_expiry" { verified = result }
            } else { continue }

            let old = checks[index]
            var row = verified ?? .unread(source: old.source ?? old.title, id: id, title: old.title,
                detail: "Verification after repair is incomplete.")
            row.receipt = safeDoctorDetail(attempt.detail)
            row.repairApplied = attempt.completed
            checks[index] = row
            try Task.checkCancellation()
            if DoctorLoopRecovery.owns(id) {
                loops = true
            } else if verified == nil {
                if live[id] != nil && id != "icloud_bridge_state" {
                    verified = await liveDoctorCheck(id: id)
                } else {
                    verified = await core.runCheck(id: id, repair: false, scope: scope)
                }
                try Task.checkCancellation()
                if let verified { checks[index] = verified.carryingReceipt(from: row) }
            }
        }
        if loops {
            try Task.checkCancellation()
            let reading = await doctorBackgroundLoopReadings()
            try Task.checkCancellation()
            DoctorLoopRecovery.replace(in: &checks, aggregate: reading.aggregate, details: reading.details)
        }
    }

    private func liveDoctorCheck(id: String) async -> CheckResult? {
        if id.hasPrefix("live.cognition.") {
            return await self.doctorCognitionChecks().first { $0.id == id }
        }
        switch id {
        case "live.mac_operation_recovery", "live.browser_operation_recovery":
            return await operationRecoveryChecks().first { $0.id == id }
        case "live.providers": return await providerDoctorCoverageCheck()
        case "live.search": return await searchDoctorCoverageCheck(probe: true)
        case "live.telegram": return await telegramDoctorCoverageCheck()
        case "live.bridges": return await bridgesDoctorCoverageCheck()
        case "live.agent_connections": return await self.doctorAgentConnectionsCheck(refresh: true)
        case "live.memory": return await memoryDoctorCoverageCheck()
        case "live.inspector_feed": return await self.doctorInspectorCheck()
        case "live.embedding_download": return await self.doctorEmbeddingDownloadCheck()
        default: return nil
        }
    }

    public func liveDoctorCoverageChecks() async -> [CheckResult] {
        var checks = await liveDoctorCoverageReadings(probeSearch: false, includeCognition: false)
        for index in checks.indices where DoctorSafeRepairPolicy.isAdverse(checks[index].status) {
            let row = checks[index]
            let available = await self.doctorLiveRepair(for: row, scope: .button)?.checkID == row.id
            checks[index].repair = available ? "Press Repair in Diagnostics → Checks to retry this live service." : nil
            checks[index].human_action = row.recoveryAction()
            checks[index].repair_available = available
            checks[index].owner = DoctorOwner.of(row, repairAvailable: available)
        }
        return checks
    }

    private func liveDoctorCoverageReadings(probeSearch: Bool, includeCognition: Bool, refreshContacts: Bool = false) async -> [CheckResult] {
        async let providers = providerDoctorCoverageCheck()
        async let telegram = telegramDoctorCoverageCheck()
        async let search = searchDoctorCoverageCheck(probe: probeSearch)
        async let tools = toolsDoctorCoverageCheck()
        async let autonomy = autonomyDoctorCoverageCheck()
        async let loops = self.doctorBackgroundLoopReadings()
        async let memory = memoryDoctorCoverageCheck()
        async let bridges = bridgesDoctorCoverageCheck()
        async let agents = self.doctorAgentConnectionsCheck(refresh: refreshContacts)
        async let inspector = self.doctorInspectorCheck()
        async let embedding = self.doctorEmbeddingDownloadCheck()
        async let pulses = self.doctorOrganPulsesCheck()
        let (loopSummary, loopDetails) = await loops
        let common = await [providers, telegram, search, tools, autonomy, loopSummary, memory, bridges, agents, inspector, embedding, pulses]
        let ownerChecks = await operationRecoveryChecks()
        let readings = common + loopDetails + [self.doctorDataRootCheck()] + ownerChecks
        return includeCognition ? readings + (await self.doctorCognitionChecks()) : readings
    }

    private func operationRecoveryChecks() async -> [CheckResult] {
        let macIssue = MacControlOperationStore(dataRoot: dataRoot).recoveryIssue
        let mac = CheckResult(source: "mac_control/operations.json",
            id: "live.mac_operation_recovery", title: "Mac action recovery",
            status: macIssue == nil ? "ok" : "fail",
            detail: macIssue ?? "Mac operation recovery completed; new effects still pass ordinary Trust and domain checks.",
            human_action: macIssue == nil ? nil : """
                Preserve and repair mac_control/operations.json, inspect affected apps with mac.look to reconcile unknown effects, then restart \
                NativeAgent. Looking and other surfaces remain available.
                """)
        let browser = BrowserClient.defaultClient(dataRoot: dataRoot)
        var issues = [browser.recoveryIssue].compactMap { $0 }
        do { issues += try await browser.canonicalRunIssues() }
        catch { issues.append(error.localizedDescription) }
        return [mac, CheckResult(source: "native_power/browser/runs.json",
            id: "live.browser_operation_recovery", title: "Browser action recovery",
            status: issues.isEmpty ? "ok" : "fail",
            detail: issues.isEmpty
                ? "Browser operation recovery completed; new effects still pass ordinary Trust and domain checks."
                : issues.joined(separator: "\n"),
            human_action: issues.isEmpty ? nil : """
                Preserve and repair the named browser run or projection feed, reconcile unknown effects by observing the existing page without \
                reopening its URL, then restart NativeAgent. Other surfaces remain available.
                """)]
    }
}
