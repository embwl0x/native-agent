import NativeAgentCore
// Blueprint: | `DrivenAgentLaunchPermission.swift` | Checked driven-agent launch permission |

public enum DrivenAgentLaunchPermission: Sendable, Equatable {
    case fullMac
    case restricted
    case denied(reason: String)

    public var codexSandbox: String { self == .fullMac ? "danger-full-access" : "workspace-write" }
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
