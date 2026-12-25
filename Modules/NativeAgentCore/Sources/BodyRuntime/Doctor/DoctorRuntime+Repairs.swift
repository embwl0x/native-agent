import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
import PersistenceCore
import ProviderRouting
import MacNerves
import Synchronization
// Blueprint: | `DoctorRuntime+Repairs.swift` | Owner repairs with receipts; search stays on its configured endpoint |

extension DoctorRuntime {
    public func doctorLiveRepair(for check: CheckResult, scope: DoctorRepairScope) async -> DoctorExecutableRepair? {
        do { return try await checkedDoctorRepair(for: check, scope: scope) }
        catch { return DoctorExecutableRepair(checkID: check.id) { throw error } }
    }

    private func checkedDoctorRepair(for check: CheckResult, scope: DoctorRepairScope) async throws -> DoctorExecutableRepair? {
        guard check.ask == nil else { return nil }
        let requestedRoot = dataRoot
        guard requestedRoot.resolvingSymlinksInPath().standardizedFileURL
            == PersistenceCore.defaultDataRoot().resolvingSymlinksInPath().standardizedFileURL else { return nil }
        switch check.id {
        case "icloud_bridge_state":
            guard check.owner != .builder else { return nil }
            return DoctorExecutableRepair(checkID: check.id) {
                await port.doctorRepairPhoneSync() ?? .unverified("Phone sync has no mounted transport, so nothing was repaired.")
            }
        case "live.memory":
            guard !check.detail.hasPrefix("quick_check on ") else { return nil }
            return DoctorExecutableRepair(checkID: check.id) {
                try await MemoryStore.shared.repairCanonicalAttachment()
                return .completed("Completed: attached the canonical memory store and reconciled its knowledge graph.")
            }
        case "live.providers":
            let pendingPath = requestedRoot.appendingPathComponent("providers/pending-surface-configuration.json")
            let pendingSelection = FileManager.default.fileExists(atPath: pendingPath.path)
            let needsProbe: Bool
            switch try await DoctorProviderPathReading.read(dataRoot: requestedRoot, turn: turn).runtime {
            case .healthy(.stale), .healthy(.failed): needsProbe = true
            default: needsProbe = false
            }
            guard pendingSelection || needsProbe else { return nil }
            if !pendingSelection {
                let snapshot = try await ProviderRouter(dataRoot: requestedRoot).checkedRoutingSnapshotReadOnly()
                guard ProviderRoutingSurfaceLookup.value(snapshot.activeProviders, "chat") != nil else { return nil }
            }
            return DoctorExecutableRepair(checkID: check.id) {
                do {
                    let routing = ProviderRouter(dataRoot: requestedRoot)
                    let snapshot = try await (FileManager.default.fileExists(atPath: pendingPath.path)
                        ? routing.checkedRoutingSnapshot()
                        : routing.checkedRoutingSnapshotReadOnly())
                    guard ProviderRoutingSurfaceLookup.value(snapshot.activeProviders, "chat") != nil else {
                        let row = await providerDoctorCoverageCheck()
                        return .unverified("Repair could not test the active provider: \(row.detail)")
                    }
                    for providerID in Set(snapshot.activeProviders.values).sorted() {
                        let test = try await NativeAgentEngine.live.providers.testProvider(providerID)
                        guard test.verdict == .passed else {
                            let problem = Self.safeDetail(test.detail ?? test.error ?? test.verdict.rawValue)
                            return .unverified(
                                "Repair attempted: the \(providerID) connection test did not pass: \(problem)")
                        }
                    }
                    let row = await providerDoctorCoverageCheck()
                    return row.status == "ok"
                        ? .completed("Completed: recovered provider selection if needed and checked the active provider connection.")
                        : .unverified("Repair attempted: \(row.detail)")
                } catch {
                    let row = await providerDoctorCoverageCheck()
                    return .unverified("Repair could not finish: \(Self.safeDetail(error.localizedDescription)) \(row.detail)")
                }
            }
        case "live.inspector_feed":
            return await port.doctorInspectorRepair(for: check)
        case DoctorEmbeddingDownloadCheck.id:
            return await DoctorEmbeddingDownloadCheck.repair(dataRoot: requestedRoot, scope: scope)
        case "live.search":
            let mayOpenDockerDesktop = scope == .button
            return DoctorExecutableRepair(checkID: check.id) {
                let research = ResearchClient(dataRoot: requestedRoot)
                guard let base = try await doctorSearchURL(), !base.isEmpty else {
                    return .unverified("Search is not configured. Use Research setup to select a SearXNG address.")
                }
                do {
                    if try await research.checkSearXNG(base: base, answering: true) {
                        guard try await doctorSearchURL() == base else {
                            return .unverified("The previous search server at \(base) answers, but the configured address changed; its new address was kept.")
                        }
                        return .unverified("No repair ran: the configured SearXNG already answers at \(base).")
                    }
                } catch where Task.isCancelled || error is CancellationError { throw CancellationError() }
                catch {
                    return .unverified("The configured search at \(base) could not be checked: \(error.localizedDescription)")
                }
                guard try await doctorSearchURL() == base else {
                    return .unverified("Repair skipped: the configured search address changed.")
                }
                let container: String
                do {
                    container = try await SystemDockerPSExecutor()
                        .startLocalSearXNG(base: base, mayOpenDockerDesktop: mayOpenDockerDesktop)
                } catch where Task.isCancelled || error is CancellationError || error is ProcessRunCancellation { throw CancellationError() }
                catch {
                    return .unverified("Web search is down: nothing answers at \(base). \(error.localizedDescription)")
                }
                guard try await doctorSearchURL() == base else {
                    return .unverified("Started container \(container.prefix(12)) for \(base), but the search setting changed.")
                }
                guard try await research.checkSearXNG(base: base, answering: true) else {
                    return .unverified("Started container \(container.prefix(12)); \(base) refused the readiness request. Check the container's logs.")
                }
                guard try await doctorSearchURL() == base else {
                    return .unverified("Started container \(container.prefix(12)) for \(base), but the search setting changed.")
                }
                return .completed("Completed: started container \(container.prefix(12)); search answers at its configured address \(base).")
            }
        case "live.telegram":
            let state = try await doctorTelegramSnapshot()
            guard state.enabled, state.tokenConfigured, !state.pollerEnabled else { return nil }
            return DoctorExecutableRepair(checkID: check.id) {
                let facade = TelegramFacade(dataRoot: dataRoot)
                let manager = port.doctorManager
                let events = EventDeadlinePhysiology.storeAndFileEvents(
                    paths: [dataRoot.appendingPathComponent("telegram/state.json")],
                    notifications: [TelegramLongPollSession.SuccessfulPoll.name])
                let before = try await facade.loadStatus(manager: manager)
                try Task.checkCancellation()
                guard before.enabled, before.tokenConfigured else {
                    return .unverified("Repair skipped: Telegram configuration changed.")
                }
                let runner = await manager.loopRunner(loopId: "telegram_poll")
                try Task.checkCancellation()
                if runner == nil {
                    let outcome = await port.doctorRestartLoop(id: "telegram_poll")
                    try Task.checkCancellation()
                    if let message = outcome.surfaceMessage {
                        return .unverified("Repair failed: \(message)")
                    }
                }
                _ = await manager.start()
                try Task.checkCancellation()
                var iterator = events.makeAsyncIterator()
                repeat {
                    try Task.checkCancellation()
                    let after = try await facade.loadStatus(manager: manager)
                    try Task.checkCancellation()
                    if let error = after.credentialIssue { throw TelegramBotError.underlying(error) }
                    if let error = after.routingIssue { throw TelegramBotError.underlying(error) }
                    if let error = after.actionableError { throw TelegramBotError.underlying(error) }
                    guard after.pollerEnabled else {
                        return .unverified("Repair attempted: Telegram's poller is still missing or stopped.")
                    }
                    if after.lastPollAt != nil, after.lastPollAt != before.lastPollAt {
                        return .completed("Completed: restarted Telegram's poller and confirmed a successful poll.")
                    }
                } while await iterator.next() != nil
                try Task.checkCancellation()
                throw TelegramBotError.underlying("Telegram poll observation ended before a successful poll was confirmed.")
            }
        case "live.bridges":
            let names = await doctorBridgeSnapshots().filter {
                $0.expected && $0.health.boundPort == nil && !$0.health.isActive
            }.map(\.name)
            guard !names.isEmpty else { return nil }
            return DoctorExecutableRepair(checkID: check.id) {
                let (completions, settled) = AsyncStream<String>.makeStream()
                defer { settled.finish() }
                for name in names {
                    try Task.checkCancellation()
                    await port.doctorStartBridge(name: name, settled: settled)
                }
                var pending = Set(names)
                for await name in completions {
                    pending.remove(name)
                    let rows = await doctorBridgeSnapshots()
                    try Task.checkCancellation()
                    for selected in names where !pending.contains(selected) {
                        let health = rows.first { $0.name == selected }?.health
                        if let failure = health?.failure { throw ToolFailureError("\(selected): \(failure)", effects: .unknown) }
                        guard health?.boundPort != nil else {
                            throw ToolFailureError("\(selected) did not report a listening port. Repair remains unconfirmed.", effects: .unknown)
                        }
                    }
                    if pending.isEmpty { return .completed("Completed: rebound \(names.joined(separator: ", ")) and verified the listening ports.") }
                }
                try Task.checkCancellation()
                return .unverified("Bridge startup observation ended. Repair remains unconfirmed.")
            }
        case DoctorLoopHealth.doctorCheckID:
            return await DoctorLoopHealth.safeRepair(manager: port.doctorManager)
        case let id where id.hasPrefix(DoctorLoopRecovery.checkPrefix):
            return await DoctorLoopRecovery.repair(
                checkID: check.id,
                manager: port.doctorManager,
                restart: { await port.doctorRestartLoop(id: $0) }
            )
        default: return await doctorCognitionRepair(for: check)
        }
    }
}
