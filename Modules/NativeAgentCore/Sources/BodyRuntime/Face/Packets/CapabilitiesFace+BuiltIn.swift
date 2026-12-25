import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `CapabilitiesFace+BuiltIn.swift` | What I was built with, by what it lets me do: each feature is always there, says so on its own row when its own owner could not be read, and folds the user's levers for it; an opened feature carries what I'm told about it |

extension CapabilitiesFace {
    private nonisolated static let macWork = "feature:native_mac_power"
    private nonisolated static let browsing = "feature:research_browser"
    private nonisolated static let support = "feature:eval_release_ops"
    private nonisolated static let services = "feature:connectors"
    private nonisolated static let watching = "feature:mac_assistant_watch_setup"
    private nonisolated static let catalog = "feature:capability_foundry"
    private nonisolated static let thisPage: Set = ["feature:skills", "feature:runnable_tools"]
    private nonisolated static let connectorAction = "connector_action:"

    private nonisolated static var surfaces: [FeatureSurfaceRecord] { featureSurfaceRecords(nowISO: NativeTimestampFormat.plainZulu(Date())) }

    @concurrent nonisolated static func features(_ engine: NativeAgentEngine) async throws -> [PartFace.Section] {
        let unread = await faults(engine), levers = await Self.levers(engine)
        let rows = surfaces.filter { !thisPage.contains($0.id) }.sorted { $0.userTitle.lowercased() < $1.userTitle.lowercased() }.map { feature -> PartFace.Row in
            let under = levers[feature.id] ?? [], fault = unread[feature.id]
            let tone = [PartFace.Tone.failed, .live].first { tone in under.contains { $0.tone == tone } }
            return .init(id: feature.id, title: feature.userTitle, detail: fault ?? feature.userLine, tone: fault == nil ? tone : .failed,
                open: "page:capabilities/capability." + feature.id, actions: fault == nil ? nil : [PartFaces.tryAgain("features")],
                rows: under.isEmpty ? nil : under)
        }
        return [.init(id: builtIn, rows: rows, folded: true)]
    }

    @MainActor private static func faults(_ engine: NativeAgentEngine) async -> [String: String] {
        func unread(_ what: String, kept: Bool, _ reason: String?) -> String? {
            reason.map { "I couldn't read \(what)" + (kept ? " again, so what's here is what I last read. " : ". ") + $0 }
        }
        let actions = unread("these actions", kept: engine.connectors.actions != nil, engine.connectors.actionsReadError)
        let found: [String: String?] = [
            macWork: unread("how these last went", kept: !engine.tools.nativeActionReceipts.isEmpty, engine.tools.nativeReceiptsReadError),
            browsing: unread("what my browser is doing", kept: false, engine.tools.browserStatusReadError),
            services: actions, watching: actions,
            support: unread("my list of exports", kept: !engine.doctor.productionExports.isEmpty, engine.doctor.productionExportsReadError),
            catalog: unread("where my features may come from and whom I trust for them", kept: false, await engine.trust.catalogReadError()),
        ]
        return found.compactMapValues { $0 }
    }

    @MainActor private static func levers(_ engine: NativeAgentEngine) -> [String: [PartFace.Row]] {
        let tools = engine.tools, doctor = engine.doctor, registry = engine.connectors.actions
        let fullMac = engine.trust.policy.map { TrustAccessModeCapabilityCatalog.fullMacGrantIsActive($0) } == true
        var under: [String: [PartFace.Row]] = [:]
        under[macWork] = tools.nativeActions.map { action -> PartFace.Row in
            let last = tools.nativeActionReceipts.last { $0.matchesAction(action.id) }
            let detail = [nativeGate(action, fullMac: fullMac), last?.detail,
                          action.dryRunAvailable == false ? "I can't preview this action." : nil].compactMap { $0 }
            let id: [String: PartFace.Value] = ["id": .string(action.id)]
            return .init(id: action.id, title: CapabilityRecord.sentenceCase(action.name), detail: detail.isEmpty ? nil : detail.joined(separator: " "),
                value: last.map { outcome($0.status) }, at: last?.createdAt, tone: last?.status == "running" ? .live : nil, actions: [
                    .init(id: "native.dry_run", label: "Preview", call: .init("native.dry_run", id)),
                    .init(id: ToolNameAliases.appAction(action.id) ?? "native.run", label: "Run", call: .init("native.run", id)),
                ])
        }
        for action in registry?.actions ?? [] {
            let last = registry?.latestReceipt.flatMap { $0.actionId == action.id ? $0 : nil }
            let detail = [action.userLine, action.dryRunAvailable == false ? "I can't preview this action." : nil].compactMap { $0 }
            under[action.connectorId == "scheduler" ? watching : services, default: []].append(.init(id: action.id,
                title: action.userTitle ?? CapabilityRecord.sentenceCase(action.name), detail: detail.isEmpty ? nil : detail.joined(separator: " "),
                value: needs(action) ?? last.map { outcome($0.status) }, at: last?.createdAt, tone: needs(action) == nil ? nil : .quiet,
                open: "page:capabilities/capability." + connectorAction + action.id,
                actions: [.init(id: "connector.dry_run", label: "Preview", call: .init("connector.dry_run", ["id": .string(action.id)]))]))
        }
        let runs = (tools.browserStatus?.activeRuns ?? []).map { run -> PartFace.Row in
            .init(id: run.id, title: "Browsing now", detail: run.url, at: run.createdAt, tone: .live,
                  actions: [.init(id: "browser.cancel", label: "Cancel", call: .init("browser.cancel", ["id": .string(run.id)]))])
        }
        under[browsing] = runs + [PartFace.Row(id: "browser-preview", title: "Try out browsing", detail: "I check a sample web address without opening the page.",
            actions: [.init(id: "browser.open", label: "Preview", call: .init("browser.preview"))])]
        under[support] = [("export", "Export my records"), ("support", "Make a support report")].map { (kind, title) -> PartFace.Row in
            let work = doctor.productionExportWork.flatMap { $0.support == (kind == "support") ? $0.startedAt : nil }
            let failure = doctor.productionExportFailure.flatMap { $0.support == (kind == "support") ? $0.detail : nil }
            let latest = doctor.productionExports.first { $0.kind == kind }
            return .init(id: kind, title: title, detail: failure.map { "I couldn't make the last one. " + $0 }, value: work == nil ? nil : "Creating",
                at: work.map(NativeTimestampFormat.plainZulu) ?? (failure == nil ? latest?.createdAt : nil),
                tone: work != nil ? .live : failure == nil ? nil : .failed,
                actions: [.init(id: "export.bundle", label: title, call: .init("export.bundle", ["support": .bool(kind == "support")]))])
        }
        under[catalog] = [.init(id: "tools.count", title: "What I can do in chat",
                                actions: [.init(id: "tools.read", label: "Read again", call: .init("tools.refresh"))])]
        if let check = engine.trust.latestCapabilityTrustEvaluation {
            under[catalog]?.append(.init(id: "trust-check", title: "Latest trust check", detail: "\(check.name ?? check.id): " + check.reasons.joined(separator: " "),
                value: CapabilityRecord.sentenceCase(check.trustTier), at: check.createdAt,
                actions: [.init(id: "capability.check_trust", label: "Check trust", call: .init("capability.check_trust", ["id": .string(check.id)]))]))
        }
        return under
    }

    nonisolated private static func needs(_ action: ConnectorActionRecord) -> String? {
        guard let status = action.connectorStatus?.lowercased() else { return nil }
        if action.enabled == false { return "Off" }
        return switch status {
        case "needs_auth": "Needs sign-in"
        case "needs_setup": "Needs setup"
        case "disabled", "off": "Off"
        case "failed", "error", "unavailable", "blocked": "Unavailable"
        default: nil
        }
    }

    nonisolated static func outcome(_ status: String) -> String {
        switch status.lowercased() {
        case "ok", "passed", "succeeded", "completed", "done": "Done"
        case "canceled": "Cancelled"
        case "error": "Failed"
        case "dry_run": "Preview only"
        default: CapabilityRecord.sentenceCase(status.replacingOccurrences(of: "_", with: " "))
        }
    }

    @MainActor static func featureDocument(_ id: String, engine: NativeAgentEngine) async -> String? {
        func document(_ title: String, _ line: String, _ name: String?, _ description: String?) -> [String] {
            [title, line] + (description.map { ["What I'm told about it:\n" + [name, $0].compactMap { $0 }.joined(separator: "\n")] } ?? [])
        }
        if id.hasPrefix(connectorAction) {
            return connectorActionDescriptors().first { connectorAction + $0.id == id }.map {
                document($0.userTitle, $0.userLine, $0.name, $0.description).joined(separator: "\n\n")
            }
        }
        guard let feature = surfaces.first(where: { $0.id == id }) else { return nil }
        var notes = document(feature.userTitle, feature.userLine, feature.name, feature.description)
        if let fault = await faults(engine)[id] { notes.append(fault) }
        if id == browsing, let receipt = engine.tools.browserStatus?.latestReceipt {
            notes.append("Last browser run: " + [outcome(receipt.status), receipt.url, receipt.createdAt].compactMap { $0 }.joined(separator: " · "))
        }
        if id == support {
            notes += engine.doctor.productionExports.map { export in
                [export.kind, export.sizeBytes.map { Int64($0).formatted(.byteCount(style: .file)) } ?? "size not recorded",
                 UserDisplayFormatters.tildifyPath(export.path), export.createdAt].compactMap { $0 }.joined(separator: " · ")
            }
        }
        return notes.joined(separator: "\n\n")
    }

    nonisolated static func nativeGate(_ action: NativeActionRecord, fullMac: Bool) -> String? {
        action.requiresApproval != false && !fullMac ? "Approval is required before this action can run. Use Trust to review its access." : nil
    }
}
