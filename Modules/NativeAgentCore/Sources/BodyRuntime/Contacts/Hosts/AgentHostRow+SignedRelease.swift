import Foundation
import NativeAgentCore
import ProviderRouting
import Security
// Blueprint: | `AgentHostRow+SignedRelease.swift` | Keep an approved contact's program current across updates signed by the same vendor |

extension AgentHostRow {
    struct SignedRelease {
        let executable, vendor, requirement: String
    }

    var isClaudeCodeLine: Bool {
        id == "claude-code" && commandLine?.permissionFlags == .claude && commandLine?.executable == "claude"
    }

    var signedRelease: SignedRelease? {
        if isCodexBridge { return SignedRelease(executable: "codex", vendor: "OpenAI", requirement: Self.codexRequirement) }
        if isClaudeCodeLine {
            return SignedRelease(executable: "claude", vendor: "Anthropic",
                                 requirement: Self.developerID("com.anthropic.claude-code", team: "Q6L2SF6YDW"))
        }
        return nil
    }

    static let codexRequirement = developerID("codex", team: "2DC432GLL2")

    private static func developerID(_ identifier: String, team: String) -> String {
        """
        identifier "\(identifier)" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "\(team)"
        """
    }

    static func signed(_ path: String, _ rule: String) -> Bool {
        var requirement: SecRequirement?
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: 0)
        guard unsafe SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess, let requirement,
              unsafe SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, flags, &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    func currentProgram(for contact: AgentPeerContact, store: AgentPeerStore) throws -> AgentACPExecutable {
        guard let release = signedRelease, contact.transport == .mcpHost, let previous = contact.approvedACPExecutable else {
            throw JobRefusal("Connect \(displayName) in Agents to approve its local program.")
        }
        _ = Self.refreshInstallations(only: id)
        guard let found = resolveExecutable(release.executable) else { throw JobRefusal(installationCheck) }
        let installed = URL(fileURLWithPath: found).standardizedFileURL.resolvingSymlinksInPath().path
        if installed == previous.path, previous.isCurrent { return previous }
        let updated = try AgentACPExecutable.capture(path: installed)
        guard updated.path == installed, Self.signed(installed, release.requirement) else {
            throw JobRefusal("The replacement \(displayName) program could not be verified as an \(release.vendor) release. Review it in Agents and reconnect.")
        }
        try updated.verify()
        return try store.refreshProgram(contact, replacing: previous, with: updated)
    }
}
