import Foundation

// Blueprint: | `CodexHandoff.swift` | `CodexHandoff.path`; One explicit handoff identity. |

public enum CodexHandoff {
    public static var path: URL {
        if let raw = ProcessInfo.processInfo.environment["NATIVE_AGENT_CODEX_HANDOFF_PATH"],
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: raw)
        }
        let install = InstallPaths.current
        let file = install.bundleIdentifier == InstallPaths.privateBundleIdentifier ? "CODEX_HANDOFF_FOR_AGENT.md" : "CODEX_HANDOFF_FOR_AGENT.md"
        return install.home.appendingPathComponent(file)
    }
}
