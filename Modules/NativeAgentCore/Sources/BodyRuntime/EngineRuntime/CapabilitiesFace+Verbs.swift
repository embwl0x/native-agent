import Foundation
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `CapabilitiesFace+Verbs.swift` | Prepare checked capability row effects |


@MainActor
extension CapabilitiesFace {
    static func checkTrust(_ engine: NativeAgentEngine, id: String) throws -> HostVerbEffect {
        guard engine.trust.capabilitySummaryError == nil,
              engine.trust.capabilitySummary?.records.contains(where: { $0.id == id }) == true else { throw stale() }
        return {
            let result = try await engine.trust.checkCapabilityTrust(id: id)
            return "\(result.name ?? result.id): \(result.trustTier). " + result.reasons.joined(separator: " ")
        }
    }

    static func connectorDryRun(_ engine: NativeAgentEngine, id: String) throws -> HostVerbEffect {
        guard let record = engine.connectors.actions?.actions.first(where: { $0.id == id }) else { throw stale() }
        guard record.dryRunAvailable != false else {
            throw PartCallError(code: "dry_run_unavailable", message: "Dry run is unavailable for this connector action.")
        }
        return {
            let receipt = try await engine.runConnectorAction(id: id, dryRun: true,
                origin: "mac_ui:connector_action:" + id, platform: engine.ports.connectorActions(engine))
            _ = try await engine.connectors.refreshActions()
            return "\(record.name): \(receipt.status)."
        }
    }

    static func nativeAction(_ engine: NativeAgentEngine, id: String, dryRun: Bool) throws -> HostVerbEffect {
        guard let record = engine.tools.nativeActions.first(where: { $0.id == id }) else { throw stale() }
        return {
            let receipt = try await engine.tools.runNativeAction(record, dryRun: dryRun, trust: engine.trust, browser: engine.ports.browserRoutes)
            return "\(record.name): \(receipt.status)" + (receipt.detail.map { ": " + $0 } ?? ".")
        }
    }

    static func previewBrowser(_ engine: NativeAgentEngine) async throws -> String? {
        let run = try await engine.tools.previewBrowser(using: engine.ports.browserRoutes)
        return "Browser dry run: \(run.status) · \(run.url ?? "URL unavailable")."
    }

    static func cancelBrowser(_ engine: NativeAgentEngine, id: String) throws -> HostVerbEffect {
        guard engine.tools.browserStatus?.activeRuns?.contains(where: { $0.id == id }) == true else { throw stale() }
        return {
            let run = try await engine.ports.browserRoutes.cancelBrowserRun(id: id, dataRoot: engine.dataRoot)
            _ = await engine.tools.refreshNativePower()
            return "Browser run: \(run.status)."
        }
    }

    static func refreshTools(_ engine: NativeAgentEngine) async throws -> String? {
        _ = try await engine.tools.loadCatalog()
        return "The tools were read again."
    }

    static func buildSkill(_ engine: NativeAgentEngine) throws -> HostVerbEffect {
        let mac = try host(engine)
        return { try await mac.buildSkillInChat() }
    }

    /// `sense.switch` on the version the row showed: a position, and that exact sense version, ready. A switch is the user's when they
    /// made it, and the user's off stays until the user turns it on; the agent's own switch is recorded as its own.
    static func switchSense(id: String, version: Int?, on: Bool?, byPerson: Bool) async throws -> HostVerbEffect {
        guard let turnsOn = on else { throw PartCallError(code: "bad_value", message: "A sense switch takes on or off; nothing changed.") }
        let (registry, record) = try await sense(id, version: version)
        guard record.status != .draft else {
            throw PartCallError(code: "not_ready", message: "This sense is not ready yet; nothing changed.")
        }
        return {
            let saved = try await registry.setStatus(id: record.id, version: record.version, status: turnsOn ? .on : .off,
                ownerAuthorized: byPerson, turn: nil)
            return saved.corner.surfaceName + " is " + (saved.status == .on ? "on" : saved.status == .off ? "off" : saved.status.rawValue) + "."
        }
    }

    static func shareSense(_ engine: NativeAgentEngine, id: String, version: Int?) async throws -> HostVerbEffect {
        let (registry, record) = try await sense(id, version: version)
        guard record.language != .native else {
            throw PartCallError(code: "not_shareable", message: "Built-in native code cannot be shared as a portable sense.")
        }
        let mac = try host(engine)
        return {
            guard let destination = try await mac.chooseSenseDestination(name: record.id + ".sense.json") else {
                return "No place was chosen; nothing was shared."
            }
            try await registry.exportBundle(id: record.id, to: destination)
            return "Shared " + record.corner.surfaceName + " to " + destination.path + "."
        }
    }

    private static func sense(_ id: String, version: Int?) async throws -> (FileSenseRegistry, SenseRecord) {
        guard let version else { throw stale() }
        guard let registry = SensesHub.shared.registry else {
            throw PartCallError(code: "senses_unavailable", message: "Senses are not connected yet; nothing changed.")
        }
        guard let record = try await SensesHub.shared.presentationRecords().0.first(where: { $0.id == id && $0.version == version }) else {
            throw stale()
        }
        return (registry, record)
    }

    static func keepAbility(_ engine: NativeAgentEngine, id: String, version seen: String?, byPerson: Bool, turn: Turn) async throws -> HostVerbEffect {
        let tools = engine.tools
        guard let tool = tools.authored.first(where: { $0.id == id }), tool.reviewedKeepDigest == seen else { throw stale() }
        let fullMac = if byPerson { false } else { try await SwiftNativeTrustCenter(dataRoot: engine.dataRoot).agentOwnsLevers(turn: turn) }
        if let refusal = tools.keepRefusal(tool, fullMac: fullMac, ownerAuthorized: byPerson, turn: turn) {
            throw PartCallError(code: "keep_refused", message: refusal)
        }
        guard tool.reviewedKeepDigest != nil || (tool.candidateDigest ?? tool.codeFingerprint) == nil
            && tool.activePath.map({ URL(fileURLWithPath: $0).pathExtension == "md" }) == true else {
            throw PartCallError(code: "version_unread", message: "Read Capabilities again before approving this ability.")
        }
        return {
            let updated = try await tools.keep(id: tool.id, version: tool.reviewedKeepDigest, byPerson: byPerson, turn: turn)
            guard try await tools.refreshAuthored(confirming: updated.id, status: "active") else {
                throw PartCallError(code: "unconfirmed", message: "Approving \(tool.name) could not be confirmed after reading it again.")
            }
            return tool.name + " is approved and on."
        }
    }

    static func switchOffAbility(_ engine: NativeAgentEngine, id: String, byPerson: Bool, turn: Turn) throws -> HostVerbEffect {
        let tools = engine.tools
        guard let tool = tools.authored.first(where: { $0.id == id }) else { throw stale() }
        return {
            let updated = try await tools.switchOff(id: tool.id, reason: "Switched off from NativeAgent.", byPerson: byPerson, turn: turn)
            guard try await tools.refreshAuthored(confirming: updated.id, status: "disabled") else {
                throw PartCallError(code: "unconfirmed", message: "Turning \(tool.name) off could not be confirmed after reading it again.")
            }
            return tool.name + " is off."
        }
    }

    private static func host(_ engine: NativeAgentEngine) throws -> any CapabilitiesFaceHost {
        guard let host = engine.ports.appTools(SwiftNativeSecurityCenter(dataRoot: engine.dataRoot), false, engine).quietHost() as? any CapabilitiesFaceHost else {
            throw PartCallError(code: "unavailable", message: "The Mac's Capabilities controls are unavailable; nothing was done.")
        }
        return host
    }

    private static func stale() -> PartCallError {
        .init(code: "stale_action", message: "This capability action is no longer available. Read Capabilities again before acting.")
    }
}
