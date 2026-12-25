import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SecurityCenter+ToolProfiles.swift` | Read checked security profiles for native and authored tools, and for a press on a page by what it sets off |

extension SecurityCenter {
    struct ToolProfile: Sendable {
        var capabilities: CapabilitySet
        var toolClass: ToolClass
        var risk: CanonicalToolRisk { SecurityCenter.displayRisk(toolClass: toolClass, capabilities: capabilities) }
    }

    package static func appraisalExpectsEffect(
        tool: String,
        input: [String: JSONValue],
        dataRoot: URL,
        turn: Turn?
    ) -> Bool {
        guard let profile = try? profile(tool: policyToolName(tool), input: input, dataRoot: dataRoot, turn: turn) else { return false }
        return !profile.capabilities.isDisjoint(with: appraisalEffectCapabilities)
            || profile.capabilities.isEmpty && profile.toolClass != .read
    }

    static func profile(
        tool: String,
        input: [String: JSONValue],
        dataRoot: URL,
        turn: Turn?,
        trustedWorkspaceRoots: [URL] = []
    ) throws -> ToolProfile {
        if AuthoredToolEffects.isPrimitiveEffect(tool) {
            let effects = AuthoredToolEffects.primitiveEffect(tool, arguments: .object(input)).capabilities.union([.toolCall])
            return ToolProfile(capabilities: effects, toolClass: PermissionLaw.effectClass(effects))
        }
        let name = ToolNameAliases.canonical(tool)
        if let press = PagePress(tool: name, input: input) {
            return ToolProfile(capabilities: press.does.capabilities.union([.browserInteraction, .toolCall]),
                               toolClass: PermissionLaw.effectClass(press.does.capabilities))
        }
        let schema = AppActionBinding.declaredSchema(name)
            ?? connectorActionIDs.first(where: { $0.value == tool }).flatMap { AppActionBinding.declaredSchema($0.key) }
        let binding: AppActionBinding? = if tool == "app" { try AppActionBinding.action(input: input, turn: turn) }
            else if schema == nil { try AppActionBinding.action(tool: name, input: input, turn: turn)
                ?? AppActionBinding.binding(ToolNameAliases.authoredAction(name), turn: turn) }
            else { nil }
        var capabilities = schema?.capabilities ?? binding?.descriptor?.schema.capabilities ?? binding?.capabilities ?? [.toolCall]
        if AuthoredToolEffects.shellReadOnly(name, input: input) {
            capabilities = [.toolCall, .safeRead]
        }
        if tool == "app" {
            if try PermissionLaw.toolClass(name, input: input, turn: turn) == .read {
                capabilities = [.toolCall, .safeRead]
            } else {
                capabilities = binding?.capabilities ?? capabilities
                capabilities.remove(.safeRead)
            }
        }
        switch schema?.effectInputPolicy ?? .fixed {
        case .fixed: break
        case .agentConnection:
            if ["endpoint", "app_bundle_id"].contains(where: { input[$0] != nil && input[$0] != .string("") }) {
                capabilities.remove(.otherAppSettingsWrite)
            }
        case .agentMessage:
            capabilities.subtract(input["dry_run"] == .bool(true) ? [.externalSend, .networkWrite] : [.networkRead, .appDataWrite])
            if try !messagesAnAgentHostByCommand(input["agent"], dataRoot: dataRoot, turn: turn) {
                capabilities.subtract([.shell, .processSpawn])
            }
        }
        if try !capabilityWritesOutsideAppData(tool: name, input: input, dataRoot: dataRoot, turn: turn, trustedWorkspaceRoots: trustedWorkspaceRoots) {
            capabilities.remove(.outsideAppDataWrite)
        }
        return ToolProfile(capabilities: capabilities, toolClass: schema?.toolClass ?? binding?.toolClass ?? .write)
    }

    private static let criticalRiskCapabilities = CapabilitySet.destructiveClass.union([.shell, .systemControl, .money, .remoteEffect])
    private static let highRiskCapabilities = CapabilitySet.userReaching.union(.desktopInteraction)
        .subtracting([.clipboardWrite, .notification])
        .union([.credentialWrite, .approvalStage, .secrets, .agentDelegate])
    private static let appraisalEffectCapabilities = CapabilitySet.sideEffecting
        .subtracting([.fileWrite, .memoryWrite, .organismStateWrite, .skillWrite, .systemPermissionReset])
        .union([.credentialWrite, .secrets])

    private static func displayRisk(toolClass: ToolClass, capabilities: CapabilitySet) -> CanonicalToolRisk {
        if !capabilities.isDisjoint(with: criticalRiskCapabilities) { return .critical }
        if !capabilities.isDisjoint(with: highRiskCapabilities)
            || capabilities.contains(.externalSend) && !capabilities.contains(.notification) { return .high }
        if !capabilities.isDisjoint(with: .sideEffecting) || capabilities.isEmpty && toolClass != .read { return .medium }
        return .low
    }

    static func messagesAnAgentHostByCommand(_ handle: JSONValue?, dataRoot: URL, turn: Turn?) throws -> Bool {
        guard case .string(let agent)? = handle, !agent.isEmpty else {
            throw ToolFailureError("Name the contact before classifying the message's effects.", effects: .none,
                owner: "Agent contacts", code: "agent_profile_unavailable",
                instruction: "Choose the contact from People and send again with its exact identity.")
        }
        do { return try AgentHostLaunches.messagesByCommand(agent: agent, dataRoot: dataRoot, turn: turn) }
        catch {
            throw ToolFailureError("The contact's effect profile is unavailable: \(error.localizedDescription)", effects: .none,
                owner: "Agent contacts and host recipes", code: "agent_profile_unavailable",
                instruction: "Repair the named contact or recipe before sending; no message was dispatched.")
        }
    }

    package static func policyToolName(_ raw: String) -> String {
        let tool = ToolNameAliases.canonical(raw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return connectorActionIDs[tool] ?? tool
    }

    static let connectorActionIDs: [String: String] = [
        "mobile_notify": "mobile.notify",
        "mac_notify": "mac.notify",
    ]
}
