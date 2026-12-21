import Foundation
import NativeAgentCore
import ProviderRouting
import Security
// Blueprint: | `AgentHostRow+Codex.swift` | Discover the signed Codex client inside the registered Desktop app |

extension AgentHostRow {
    var isCodexBridge: Bool {
        id == "codex" && format == .codexTOML && commandLine?.permissionFlags == .codex && commandLine?.executable == "codex"
    }

    static func desktopCodex(in apps: [URL]) -> String? {
        for app in apps where Bundle(url: app)?.bundleIdentifier == "com.openai.codex" {
            let resources = app.resolvingSymlinksInPath().appendingPathComponent("Contents/Resources")
            for leaf in ["codex-cli/CodexCLI.app/Contents/MacOS/codex", "codex"] {
                let path = resources.appendingPathComponent(leaf).resolvingSymlinksInPath().path
                if path.hasPrefix(resources.path + "/"), FileManager.default.isExecutableFile(atPath: path), signedCodex(path) {
                    return path
                }
            }
        }
        return nil
    }

    private static func signedCodex(_ path: String) -> Bool {
        signed(path, codexRequirement)
    }
}
