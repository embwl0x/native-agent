import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `CapabilitiesFace.swift` | Compose owner-backed capability readings for the face |

enum CapabilitiesFace {
    static let notifications = [AbilityStore.WakeUsage.didChange, SensesHub.DidBecomeReady.name]
    static func paths(_ root: URL) -> [URL] { [defaultPersonaRoot(dataRoot: root).appendingPathComponent("skills/bodies")] }

    @MainActor static func reader(_ engine: NativeAgentEngine) -> PartFaces.Read {
        let changed: @MainActor @Sendable () async -> Void = { [weak pages = engine.pages] in
            _ = await pages?.refresh(page: "capabilities")
        }
        engine.trust.capabilitiesDidChange = changed
        engine.tools.capabilitiesDidChange = changed
        engine.doctor.capabilitiesDidChange = changed
        engine.connectors.capabilitiesDidChange = changed
        // The chat-tool catalog is its owner's costly read (every tool weighed by Trust): it runs at launch and when abilities, Trust policy or
        // Mac access change, never on each page read; the page draws what the owner last published.
        let tools = engine.tools, pages = engine.pages
        let inputs = ["trust/policy.json", "security/mac_integration_permissions.json"].map { engine.dataRoot.appendingPathComponent($0) }
        Task { @MainActor in
            await EventDeadlinePhysiology.refreshOnChanges(paths: inputs, notifications: [AbilityStore.DidChange.name]) {
                _ = await tools.refreshCatalog()
                _ = await pages.refresh(page: "capabilities")
            }
        }
        return { [weak engine] in
            guard let engine else { throw PartCallError(code: "unavailable", message: "The Capabilities owner has closed.") }
            return await read(engine)
        }
    }

    @concurrent nonisolated static func read(_ engine: NativeAgentEngine) async -> (face: PartFace, epoch: UInt64) {
        let epoch = UInt64(Date().timeIntervalSince1970 * 1000)
        let state = await MainActor.run {
            let trust = engine.trust
            return (summary: trust.capabilitySummary, summaryError: trust.capabilitySummaryError, policy: trust.policy,
                    policyError: trust.policyReadError)
        }
        var sections: [PartFace.Section] = []
        if let failure = state.summaryError {
            sections.append(issue("inventory-read", "What I can do", failure))
        } else if state.summary == nil {
            sections.append(.init(id: "inventory-wait", title: "Reading what I can do", style: .waiting, rows: []))
        }
        let grown = await grownRows(engine.tools, dataRoot: engine.dataRoot)
        if case .failure(let error) = grown {
            sections.append(issue("abilities-read", "My abilities", "Their versions and switches could not be read: " + error.localizedDescription))
        }
        if let summary = state.summary {
            let abilities: [String: Ability] = if case .success(let read) = grown { read } else { [:] }
            sections += inventory(CapabilityRecord.displayRecords(summary.records), abilities: abilities, stale: state.summaryError != nil)
        }
        sections.append(await catalog(engine.trust))
        sections += await senses()
        sections += await chatTools(engine)
        sections += await guidance(engine.tools)
        if let kernel = state.policy.map(TrustFacade.autonomyKernel(for:)) {
            let summary: [PartFace.Row] = [
                .init(id: "autonomy", title: "Autonomy", detail: kernel.disabledReason, value: kernel.status, tone: tone(kernel.status)),
                .init(id: "autonomy-mode", title: "Mode", value: kernel.mode ?? "Mode unavailable"),
            ]
            sections.append(.init(id: "guardrails", title: "Guardrails", style: .values, rows: summary + kernel.guardrails.map {
                .init(id: $0.id, title: $0.title, value: $0.status, tone: tone($0.status))
            }))
        } else if let failure = state.policyError {
            sections.append(issue("guardrails", "Guardrails", failure))
        } else {
            sections.append(.init(id: "guardrails", title: "Guardrails", style: .waiting,
                rows: [.init(id: "guardrails-unread", title: "Trust policy has not been read")]))
        }
        sections += await actionSections(engine)
        return (.init(title: "Capabilities", line: line(state.summary, error: state.summaryError), sections: sections), epoch)
    }

    private static func line(_ summary: CapabilitySummaryResponse?, error: String?) -> String? {
        guard error == nil, let counts = summary?.summary else { return nil }
        let ready = counts.active == counts.total ? "all ready to use" : "\(counts.active) ready to use"
        var line = "I have \(counts.total) \(counts.total == 1 ? "capability" : "capabilities")"
        if counts.total > 0 { line += ", " + ready }
        return line + "."
    }

    nonisolated private static func inventory(_ records: [CapabilityRecord], abilities: [String: Ability], stale: Bool) -> [PartFace.Section] {
        let staleNote = "These are the last read capabilities; the read above failed."
        guard !records.isEmpty else {
            return [.init(id: "inventory", title: "My abilities", footer: stale ? staleNote : nil,
                rows: [.init(id: "inventory-empty", title: "No capabilities in the read inventory", tone: .quiet)])]
        }
        var waiting: [PartFace.Row] = [], ungrouped: [PartFace.Row] = [], builtIn: [PartFace.Row] = [], switchedOff: [PartFace.Row] = []
        var groups: [String: (title: String, rows: [PartFace.Row])] = [:]
        for record in records {
            if let ability = abilities[record.id] {
                if ability.off { switchedOff.append(ability.row) }
                else if ability.waits { waiting.append(ability.row) }
                else { groups[ability.purpose, default: (ability.title, [])].rows.append(ability.row) }
                continue
            }
            let row = capabilityRow(record)
            let off = ["disabled", "off"].contains(record.status?.lowercased() ?? "")
            if off { switchedOff.append(row) }
            else if row.tone == .attention || row.tone == .failed { waiting.append(row) }
            // `tool:<id>` is an ability's inventory id (capabilityRecordsFull); every other record is built in.
            else if record.id.hasPrefix("tool:") { ungrouped.append(row) }
            else { builtIn.append(row) }
        }
        let parents = groups.sorted { $0.value.title.localizedCaseInsensitiveCompare($1.value.title) == .orderedAscending }.map {
            PartFace.Row(id: "abilities:" + $0.key, title: $0.value.title, value: String($0.value.rows.count), rows: $0.value.rows)
        }
        var sections: [PartFace.Section] = []
        if !waiting.isEmpty {
            sections.append(.init(id: "review", title: "Waiting on you or not ready", footer: stale ? "Review state is from the last successful read."
                : "Open an ability to read its exact version, code and evidence before approving it.", rows: waiting))
        }
        if !(parents + ungrouped).isEmpty {
            sections.append(.init(id: "inventory", title: "My abilities", footer: stale ? staleNote : nil, rows: parents + ungrouped))
        }
        if !builtIn.isEmpty {
            sections.append(.init(id: "built-in", title: "Built in", footer: stale ? staleNote : nil, rows: builtIn))
        }
        if !switchedOff.isEmpty {
            sections.append(.init(id: "off", title: "Switched off", footer: "Off until turned on again. Open one to read its exact version first.",
                                  rows: switchedOff, folded: true))
        }
        return sections
    }

    nonisolated private static func capabilityRow(_ record: CapabilityRecord) -> PartFace.Row {
        .init(id: record.id, title: CapabilityRecord.title(for: record), detail: CapabilityRecord.description(for: record),
            value: "\(kindLabel(record.kind)) · \(riskLabel(record.riskClass)) · \(statusLabel(record.status))",
            tone: tone(record.status))
    }

    nonisolated private static func kindLabel(_ kind: String?) -> String {
        guard let kind else { return "Kind unavailable" }
        switch kind.lowercased() {
        case "feature", "feature_surface": return "Built in"
        case "skill": return "Ability"
        case "tool": return "Tool"
        case "connector": return "Connector"
        case "connector_action": return "Connector action"
        default: return kind
        }
    }

    nonisolated private static func riskLabel(_ riskClass: String?) -> String {
        guard let riskClass else { return "Risk unavailable" }
        switch riskClass.lowercased() {
        case "manifest_setup": return "Setup"
        case "app_data": return "App data"
        case "instruction": return "Guidance"
        case "routine": return "Routine"
        case "sandboxed_tool": return "Sandboxed"
        case "read_only": return "Read only"
        case "notify_or_shadow": return "Notify"
        case "trust_gated": return "Trust gated"
        case "network_read": return "Reads web"
        case "network_write": return "Writes online"
        case "file_access": return "Reads files"
        case "approval_gated": return "Needs approval"
        case "safety_surface": return "Safety"
        case "app_owned_tool": return "App tool"
        case "risky_tool": return "Elevated"
        case "low": return "Low risk"
        case "medium": return "Medium risk"
        case "high": return "High risk"
        default: return riskClass
        }
    }

    nonisolated private static func statusLabel(_ status: String?) -> String {
        guard let status else { return "Status unavailable" }
        switch status.lowercased() {
        case "active": return "Active"
        case "installed": return "Installed"
        case "ready": return "Ready"
        case "configured": return "Configured"
        case "ok", "passed", "succeeded", "completed": return "Ready"
        case "trusted": return "Trusted"
        case "running": return "Running"
        case "disabled", "off": return "Off"
        case "failed", "error": return "Failed"
        case "blocked": return "Blocked"
        case "review": return "In review"
        case "proposal", "proposed": return "Proposed"
        case "draft", "drafted": return "Draft"
        case "needs_setup": return "Needs setup"
        case "pending_approval": return "Pending approval"
        case "untrusted": return "Untrusted"
        case "unavailable": return "Unavailable"
        default: return status
        }
    }

    private static func catalog(_ owner: TrustFacade) async -> PartFace.Section {
        let trust = await MainActor.run {
            (catalogRefresh: owner.catalogRefresh, capabilityCatalogSources: owner.capabilityCatalogSources, capabilityNetwork: owner.capabilityNetwork,
             latestCapabilityTrustEvaluation: owner.latestCapabilityTrustEvaluation)
        }
        let sourceFailure = trust.catalogRefresh?.failedEndpoints.contains("catalog sources") == true
        let networkFailure = trust.catalogRefresh?.failedEndpoints.contains("capability trust") == true
        let sources = trust.catalogRefresh == nil || sourceFailure ? "Unavailable" : String(trust.capabilityCatalogSources.count)
        let trusted = networkFailure ? nil : trust.capabilityNetwork?.summary.map { String($0.trusted) }
        var rows: [PartFace.Row] = [
            .init(id: "catalog-sources", title: "Sources", value: sources, tone: sourceFailure ? .failed : .plain),
            .init(id: "catalog-trusted", title: "Trusted", value: trusted ?? "Not read", tone: networkFailure ? .failed : .plain),
        ]
        if let evaluation = trust.latestCapabilityTrustEvaluation {
            rows.append(.init(id: evaluation.id, title: "Latest check",
                detail: "\(evaluation.name ?? evaluation.id): " + evaluation.reasons.joined(separator: " "),
                value: evaluation.trustTier, at: evaluation.createdAt,
                actions: [.init(id: "capability.check_trust", label: "Check trust",
                    call: .init("capability.check_trust", ["id": .string(evaluation.id)]))]))
        } else {
            rows.append(.init(id: "catalog-check-unread", title: "Latest check", value: "No check in this session"))
        }
        if let receipt = trust.catalogRefresh, receipt.isStale {
            rows.append(.init(id: "catalog-read", title: "Catalog read incomplete",
                detail: receipt.failedEndpoints.joined(separator: ", "), tone: .failed))
        }
        return .init(id: "catalog", title: "Catalog", style: .values, rows: rows)
    }

    nonisolated static func issue(_ id: String, _ title: String, _ detail: String) -> PartFace.Section {
        .init(id: id, title: title, rows: [.init(id: id, title: "Could not read this", detail: detail, tone: .failed)])
    }

    nonisolated static func tone(_ status: String?) -> PartFace.Tone {
        guard let status else { return .quiet }
        switch status.lowercased() {
        case "active", "installed", "ready", "configured", "ok", "passed", "succeeded", "completed", "trusted": return .done
        case "running": return .live
        case "failed", "error", "blocked": return .failed
        case "review", "proposal", "draft", "drafted", "needs_setup", "pending_approval", "untrusted", "unavailable": return .attention
        default: return .quiet
        }
    }
}
