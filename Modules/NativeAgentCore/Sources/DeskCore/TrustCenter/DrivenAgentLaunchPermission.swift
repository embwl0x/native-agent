import NativeAgentCore
// Blueprint: | `DrivenAgentLaunchPermission.swift` | Checked driven-agent launch permission |

/// Every driven-agent launch uses explicit checked values so a downgrade cannot inherit broader thread or CLI defaults.
public enum DrivenAgentLaunchPermission: Sendable, Equatable {
    case fullMac
    case restricted
    case denied(reason: String)

    public var codexSandbox: String { self == .fullMac ? "danger-full-access" : "workspace-write" }
    /// Unattended: nobody is there to answer an approval either way.
    public var codexApprovalPolicy: String { "never" }

    public func arguments(_ flags: AgentHostCommandLine.PermissionFlags) -> [String] {
        switch flags {
        case .codex: return ["-c", "sandbox_mode=\"\(codexSandbox)\"", "-c", "approval_policy=\"\(codexApprovalPolicy)\""]
        case .claude: return self == .fullMac
            ? ["--permission-mode", "bypassPermissions"]
            : ["--restricted", "--strict-mcp-config", "--permission-mode", "plan", "--permission-prompts", "none"]
        }
    }
}
