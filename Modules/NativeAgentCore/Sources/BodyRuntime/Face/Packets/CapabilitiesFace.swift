import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `CapabilitiesFace.swift` | Compose owner-backed capability readings for the face |

enum CapabilitiesFace {
    static let notifications = [AbilityStore.WakeUsage.didChange, SensesHub.DidBecomeReady.name]

    @MainActor static func reader(_ engine: NativeAgentEngine) -> PartFaces.Read {
        let changed: @MainActor @Sendable () async -> Void = { [weak pages = engine.pages] in
            _ = await pages?.refresh(page: "capabilities")
        }
        engine.trust.capabilitiesDidChange = changed
        engine.tools.capabilitiesDidChange = changed
        engine.doctor.capabilitiesDidChange = changed
        engine.connectors.capabilitiesDidChange = changed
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
            return (summary: trust.capabilitySummary, summaryError: trust.capabilitySummaryError)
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
        sections += await senses()
        sections += guidance()
        sections += await chatTools(engine)
        sections += await actionSections(engine)
        sections.append(await catalog(engine.trust))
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
            if record.id.hasPrefix("connector_action:") { continue }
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
        let kind = kindLabel(record.kind) + ", " + riskLabel(record.riskClass).lowercased() + "."
        let told = record.description.flatMap { $0.isEmpty ? nil : toldWords + "\n" + $0 }
        let words = record.userLine ?? told ?? (record.kind == "tool" ? "An additional tool I can use for your tasks." : nil)
        return .init(id: record.id, title: CapabilityRecord.title(for: record),
            detail: [words, kind].compactMap { $0 }.joined(separator: "\n"),
            value: statusLabel(record.status), tone: tone(record.status),
            open: record.userLine == nil || record.description == nil ? nil : capabilityLink(record.id))
    }

    nonisolated static func capabilityLink(_ id: String) -> String { "page:capabilities/capability." + id }

    static let toldWords = "What I'm told about it:"

    nonisolated private static func kindLabel(_ kind: String?) -> String {
        guard let kind else { return "Kind unavailable" }
        switch kind.lowercased() {
        case "feature", "feature_surface": return "Built in"
        case "tool": return "Tool"
        case "connector": return "Connector"
        case "connector_action": return "Connector action"
        default: return kind
        }
    }

    nonisolated static func riskLabel(_ riskClass: String?) -> String {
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

    nonisolated static func statusLabel(_ status: String?) -> String {
        guard let status else { return "Status unavailable" }
        switch status.lowercased() {
        case "active": return "Active"
        case "installed": return "Installed"
        case "ready": return "Ready"
        case "configured": return "Configured"
        case "ok", "passed", "succeeded", "completed", "healthy", "connected": return "Ready"
        case "needs_auth": return "Needs sign-in"
        case "unknown": return "Not checked"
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

    nonisolated static func outcomeLabel(_ status: String) -> String {
        switch status.lowercased() {
        case "ok", "passed", "succeeded", "completed", "done": return "Done"
        case "cancelled", "canceled": return "Cancelled"
        case "dry_run": return "Dry run"
        case "failed", "error": return "Failed"
        case "blocked": return "Blocked"
        case "running": return "Running"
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
        case "active", "installed", "ready", "configured", "ok", "passed", "succeeded", "completed", "trusted", "healthy", "connected": return .done
        case "running": return .live
        case "failed", "error", "blocked": return .failed
        case "review", "proposal", "draft", "drafted", "needs_setup", "needs_auth", "pending_approval", "untrusted", "unavailable": return .attention
        default: return .quiet
        }
    }
}
