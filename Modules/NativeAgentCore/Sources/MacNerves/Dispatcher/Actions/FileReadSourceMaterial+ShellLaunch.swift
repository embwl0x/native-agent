import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `FileReadSourceMaterial+ShellLaunch.swift` | Prepare source-material shell launches with the Git read fence |

extension FileReadSourceMaterial {
    package static func shellReadLaunch(words: [String], cwd: String, dataRoot: URL, turn: Turn?) -> (arguments: [String], environment: [String: String]) {
        let ctx = ConnectorActionContext(repoRoot: URL(fileURLWithPath: cwd),
            fileAccess: ["mode": .string("full"), "sandbox": .string("danger-full-access")], dataRoot: dataRoot, turn: turn)
        var command = words
        if command.first == "/usr/bin/git" {
            command.insert(contentsOf: FileSystemActions.gitReadOnlyConfigOverrideArgs, at: 1)
            // Diff/show/log must not invoke conversion or external diff helpers.
            if let operation = words.dropFirst().first, operation != "status" {
                command.insert(contentsOf: ["--no-ext-diff", "--no-textconv"], at: 2 + FileSystemActions.gitReadOnlyConfigOverrideArgs.count)
            }
        }
        let profile = FileSystemActions.gitReadOnlySandboxProfile(ctx,
            denyingReadRoots: MacControlSensitivePathFence.credentialRoots(dataRoot: dataRoot))
        return (["-p", profile] + command,
                FileSystemActions.gitReadOnlyEnvironment)
    }
}
