import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `FileReadSourceMaterial+ShellLaunch.swift` | Prepare source-material shell launches with the Git read fence |

extension FileReadSourceMaterial {
    package static func shellReadLaunch(words: [String], cwd: String, dataRoot: URL, turn: Turn?) throws
        -> (arguments: [String], environment: [String: String]) {
        let ctx = ConnectorActionContext(repoRoot: URL(fileURLWithPath: cwd),
            fileAccess: ["mode": .string("full"), "sandbox": .string("danger-full-access")], dataRoot: dataRoot, turn: turn)
        var command = words
        if command.first == "/usr/bin/git" {
            command[0] = try FileSystemActions.gitExecutablePath().get()
            command.insert(contentsOf: FileSystemActions.gitReadOnlyConfigOverrideArgs, at: 1)
            if let operation = words.dropFirst().first, operation != "status" {
                command.insert(contentsOf: ["--no-ext-diff", "--no-textconv"], at: 2 + FileSystemActions.gitReadOnlyConfigOverrideArgs.count)
            }
        }
        if command.first == "/usr/sbin/lsof" { command.insert("-l", at: 1) }
        var profile = FileSystemActions.gitReadOnlySandboxProfile(ctx,
            denyingReadRoots: MacControlSensitivePathFence.credentialRoots(dataRoot: dataRoot)
                + MacControlSensitivePathFence.bannedHomePrefixes.map {
                    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0)
                })
        if command.first == "/usr/bin/pgrep" { profile += "\n(allow mach-lookup (global-name \"com.apple.sysmond\"))" }
        return (["-p", profile] + command,
                FileSystemActions.gitReadOnlyEnvironment)
    }
}
