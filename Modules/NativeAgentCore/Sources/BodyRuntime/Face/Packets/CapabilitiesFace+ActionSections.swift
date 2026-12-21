import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `CapabilitiesFace+ActionSections.swift` | Present connector and native actions and checked readiness |


@MainActor
extension CapabilitiesFace {
    @concurrent nonisolated static func actionSections(_ engine: NativeAgentEngine) async -> [PartFace.Section] {
        let (tools, connectors, policy) = await MainActor.run {
            ((nativeActionReceipts: engine.tools.nativeActionReceipts, nativePowerRefresh: engine.tools.nativePowerRefresh),
             (actionsReadError: engine.connectors.actionsReadError, actions: engine.connectors.actions), engine.trust.policy)
        }
        let fullMac = policy.map { TrustAccessModeCapabilityCatalog.fullMacGrantIsActive($0) } == true
        let nativeRows = NativeActionRoutes.swiftNativeActionRecords().map { action in
            let receipt = tools.nativeActionReceipts.last { $0.matchesAction(action.id) }
            var details = [nativeGate(action, fullMac: fullMac), receipt?.detail].compactMap { $0 }
            if action.dryRunAvailable == false { details.append("Dry run is unavailable for this action.") }
            let id: [String: PartFace.Value] = ["id": .string(action.id)]
            return PartFace.Row(id: action.id, title: CapabilityRecord.sentenceCase(action.name),
                detail: details.isEmpty ? nil : details.joined(separator: " "),
                value: [action.risk.map { riskLabel($0) }, receipt.map { outcomeLabel($0.status) }].compactMap { $0 }.joined(separator: " · "),
                at: receipt?.createdAt,
                tone: receipt.map { tone($0.status) }, actions: [
                    .init(id: "native.dry_run", label: "Dry run", call: .init("native.dry_run", id)),
                    .init(id: runActionID(action), label: "Run", call: .init("native.run", id)),
                ])
        }
        var connectorRows: [PartFace.Row] = []
        if let failure = connectors.actionsReadError {
            connectorRows.append(.init(id: "connector-read", title: "Connector actions could not be read", detail: failure, tone: .failed))
        }
        if let registry = connectors.actions {
            connectorRows += registry.actions.map { action in
                .init(id: action.id, title: action.userTitle ?? CapabilityRecord.sentenceCase(action.name),
                    detail: [action.userLine, action.dryRunAvailable == false ? "Dry run is unavailable." : nil].compactMap { $0 }.joined(separator: "\n"),
                    value: action.connectorStatus.map { statusLabel($0) } ?? "Built in", tone: action.connectorStatus.map { tone($0) } ?? .plain,
                    open: capabilityLink("connector_action:" + action.id),
                    actions: [.init(id: "connector.dry_run", label: "Dry run", call: .init("connector.dry_run", ["id": .string(action.id)]))])
            }
            if registry.actions.isEmpty { connectorRows.append(.init(id: "connector-empty", title: "No registered connector actions")) }
            if let receipt = registry.latestReceipt {
                let action = registry.actions.first(where: { $0.id == receipt.actionId })
                let name = action?.userTitle ?? (action?.name ?? receipt.name).map { CapabilityRecord.sentenceCase($0) }
                connectorRows.append(.init(id: "connector-receipt", title: "Latest connector action", detail: name ?? receipt.actionId,
                    value: outcomeLabel(receipt.status), at: receipt.createdAt, tone: tone(receipt.status)))
            }
        }
        let nativeReadFailure = tools.nativePowerRefresh.flatMap { receipt in
            receipt.isStale ? "Some action receipts or browser status could not be read: " + receipt.failedEndpoints.joined(separator: ", ") : nil
        }
        return [
            .init(id: "mac-actions", title: "Mac actions", footer: nativeReadFailure, rows: nativeRows),
            .init(id: "connector-actions", title: "Connector actions",
                style: connectors.actions == nil && connectors.actionsReadError == nil ? .waiting : .list, rows: connectorRows),
            await checks(engine),
        ]
    }

    nonisolated private static func checks(_ engine: NativeAgentEngine) async -> PartFace.Section {
        let (doctor, tools) = await MainActor.run {
            let doctor = engine.doctor, tools = engine.tools
            return ((productionExportRefresh: doctor.productionExportRefresh,
                     productionExports: doctor.productionExports, productionExportWork: doctor.productionExportWork,
                     productionExportFailure: doctor.productionExportFailure),
                    (browserDryRunPreview: tools.browserDryRunPreview, browserDryRunError: tools.browserDryRunError,
                     browserDryRunStartedAt: tools.browserDryRunStartedAt, browserStatus: tools.browserStatus))
        }
        let unread = doctor.productionExportRefresh == nil
        let missingExports = unread || doctor.productionExportRefresh?.failedEndpoints.contains("production exports") == true
        let browser = tools.browserDryRunPreview
        var rows: [PartFace.Row] = [
            .init(id: "browser-preview", title: "Browser dry run", detail: tools.browserDryRunError ?? browser?.url,
                value: tools.browserDryRunStartedAt != nil ? "Running" : tools.browserDryRunError != nil ? "Failed"
                    : browser?.status ?? "No preview in this session",
                at: tools.browserDryRunStartedAt.map(NativeTimestampFormat.plainZulu) ?? (tools.browserDryRunError == nil ? browser?.createdAt : nil),
                tone: tools.browserDryRunStartedAt != nil ? .live : tools.browserDryRunError == nil ? tone(browser?.status) : .failed,
                actions: [.init(id: "browser.open", label: "Run", call: .init("browser.preview"))]),
        ]
        for run in tools.browserStatus?.activeRuns ?? [] {
            rows.append(.init(id: run.id, title: "Browser run", detail: run.url, value: run.status, at: run.createdAt,
                tone: .live, actions: [.init(id: "browser.cancel", label: "Cancel", call: .init("browser.cancel", ["id": .string(run.id)]))]))
        }
        if let receipt = tools.browserStatus?.latestReceipt {
            rows.append(.init(id: "browser-receipt", title: "Latest browser run", detail: receipt.url,
                value: receipt.status, at: receipt.createdAt, tone: tone(receipt.status)))
        }
        for (id, title) in [("export", "Export"), ("support", "Support bundle")] {
            let latest = doctor.productionExports.first { $0.kind == id }
            let work = doctor.productionExportWork.flatMap { $0.support == (id == "support") ? $0.startedAt : nil }
            let failure = doctor.productionExportFailure.flatMap { $0.support == (id == "support") ? $0.detail : nil }
            rows.append(.init(id: id, title: title, detail: failure ?? latest?.path,
                value: work != nil ? "Creating" : failure != nil ? "Failed"
                    : latest.map { $0.sizeBytes.map { "\($0) bytes" } ?? "Size unavailable" }
                        ?? (missingExports ? "Not read" : "No recorded export"),
                at: work.map(NativeTimestampFormat.plainZulu) ?? (failure == nil ? latest?.createdAt : nil),
                tone: work != nil ? .live : failure == nil ? .quiet : .failed,
                actions: [.init(id: "export.bundle", label: title, call: .init("export.bundle", ["support": .bool(id == "support")]))]))
        }
        if let receipt = doctor.productionExportRefresh, receipt.isStale {
            rows.append(.init(id: "checks-read", title: "Export list read incomplete",
                detail: receipt.failedEndpoints.joined(separator: ", "), tone: .failed))
        } else if doctor.productionExportRefresh == nil {
            rows.append(.init(id: "checks-unread", title: "Export list has not been read", tone: .quiet))
        }
        return .init(id: "checks", title: "Checks", rows: rows)
    }

    nonisolated static func runActionID(_ action: NativeActionRecord) -> String { ToolNameAliases.appAction(action.id) ?? "native.run" }

    nonisolated static func nativeGate(_ action: NativeActionRecord, fullMac: Bool) -> String? {
        action.requiresApproval != false && !fullMac ? "Approval is required before this action can run. Use Trust to review its access." : nil
    }
}
