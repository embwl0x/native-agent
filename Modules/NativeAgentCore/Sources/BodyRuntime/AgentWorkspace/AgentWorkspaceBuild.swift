// Blueprint: | `AgentWorkspaceBuild.swift` | Discover build-room pages and locations |

enum AgentWorkspaceBuild {
    static let destinations: [AgentWorkspaceDestination] = [
        .init(id: "code", title: "Code", summary: "The source checkout: branch, changes, commits and recent builder runs.",
              tool: nil, tools: ["git_diff", "git_log", "shell", "swift_build"]),
    ]

    static let readTools: Set<String> = ["git_diff", "git_log", "clipboard_read"]
}
