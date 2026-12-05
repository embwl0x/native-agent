import Foundation
import PersistenceCore
// Blueprint: | `SwiftNativeMacControl+Shell.swift` | Mac shell operation execution and bounded output receipt |

extension SwiftNativeMacControl {
    func handleShell(_ body: [String: JSONValue]) async throws -> MacControlResult {
        guard let command = body["command"]?.stringValue, !command.isEmpty else {
            throw MacControlError.missingField("command")
        }
        let timeout = max(1, min(body["timeout"]?.integerValue.flatMap(Int.init(exactly:)) ?? 60, 120))
        let started = now()
        let result = try await processAdapter.run(
            executable: "/bin/sh",
            arguments: ["-c", command],
            timeoutSeconds: timeout
        )
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        return MacControlResult(
            ok: result.exitCode == 0 && !result.timedOut,
            action: "shell",
            output: .object([
                "command": .string(String(command.prefix(200))),
                "stdout": .string(String(result.stdout.prefix(4000))),
                "stderr": .string(String(result.stderr.prefix(2000))),
                "exit_code": .int(Int64(result.exitCode)),
                "timed_out": .bool(result.timedOut),
                "stdout_truncated": .bool(result.stdoutTruncated || result.stdout.count > 4000),
                "stderr_truncated": .bool(result.stderrTruncated || result.stderr.count > 2000),
            ]),
            error: result.timedOut
                ? "shell timed out"
                : (result.exitCode == 0 ? nil : "shell exit \(result.exitCode)"),
            durationMs: durationMs
        )
    }
}
