import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftNativeSecurityCenter+ToolProfiles.swift` | Read checked security profiles for native and authored tools |

extension SwiftNativeSecurityCenter {
    struct ToolProfile: Sendable {
        var capabilities: CapabilitySet
        var risk: CanonicalToolRisk
    }

    /// Pure classification through the authorization profile owner grants no permission and records no effects.
    public static func canonicalToolRisk(
        tool: String,
        input: [String: JSONValue],
        dataRoot: URL,
        turn: Turn?,
        trustedWorkspaceRoots: [URL] = []
    ) -> CanonicalToolRisk {
        do {
            return try profile(tool: policyToolName(tool), input: input, dataRoot: dataRoot, turn: turn,
                               trustedWorkspaceRoots: trustedWorkspaceRoots).risk
        } catch {
            // Advisory projections retain unknown classification. Admission below uses the throwing profile and reports the concrete cause.
            return .unavailable
        }
    }

    /// Project the declaration; argument policy only narrows the declared effects.
    static func profile(
        tool: String,
        input: [String: JSONValue],
        dataRoot: URL,
        turn: Turn?,
        trustedWorkspaceRoots: [URL] = []
    ) throws -> ToolProfile {
        if AuthoredToolEffects.isPrimitiveEffect(tool) {
            let effects = AuthoredToolEffects.primitiveEffect(tool, arguments: .object(input)).capabilities.union([.toolCall])
            return ToolProfile(capabilities: effects, risk: displayRisk(toolClass: PermissionLaw.effectClass(effects), capabilities: effects))
        }
        let name = ToolNameAliases.canonical(tool)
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
        return ToolProfile(capabilities: capabilities, risk: displayRisk(
            toolClass: schema?.toolClass ?? binding?.toolClass ?? .write, capabilities: capabilities))
    }

    private static func displayRisk(toolClass: ToolClass, capabilities: CapabilitySet) -> CanonicalToolRisk {
        let severity: [CapabilitySet: CanonicalToolRisk] = [
            .shell: .critical, .filesystemDelete: .critical, .destructive: .critical,
            .systemControl: .critical, .money: .critical, .remoteEffect: .critical,
            .processSpawn: .high, .credentialWrite: .high, .otherAppSettingsWrite: .high,
            .outsideAppDataWrite: .high, .axInjection: .high, .macControl: .high,
            .browserInteraction: .high, .externalSend: .high, .approvalStage: .high, .secrets: .high,
            .filesystemWrite: .medium, .appDataWrite: .medium, .networkWrite: .medium,
            .clipboardWrite: .medium, .notification: .medium, .imageGeneration: .medium,
            .ledgerWrite: .medium, .agentDelegate: .high,
        ]
        return severity.compactMap { bit, risk -> CanonicalToolRisk? in
            guard capabilities.contains(bit) else { return nil }
            return bit == .externalSend && capabilities.contains(.notification) ? .medium : risk
        }.max() ?? (capabilities.isEmpty && toolClass != .read ? .medium : .low)
    }


    /// The checked contact owner resolves IDs, names and handles, then reads the exact host recipe. Missing assembly/contact/recipe is unavailable.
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

    /// Canonical names share the alias owner; chat wrappers are judged by their connector action identity.
    package static func policyToolName(_ raw: String) -> String {
        let tool = ToolNameAliases.canonical(raw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return connectorActionIDs[tool] ?? tool
    }

    static let connectorActionIDs: [String: String] = [
        "mobile_notify": "mobile.notify",
        "mac_notify": "mac.notify",
    ]
}
