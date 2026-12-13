import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MacControl+Spotlight.swift` | Bounded Spotlight file search and partial-result receipts |

extension MacControl {
    func handleSpotlight(_ body: [String: JSONValue]) async throws -> MacControlResult {
        let query = body["query"]?.stringValue ?? body["q"]?.stringValue ?? ""
        if query.isEmpty {
            throw MacControlError.missingField("query")
        }
        let limit = max(1, min(body["limit"]?.integerValue.flatMap(Int.init(exactly:)) ?? 10, 200))
        let started = now()
        let roots = [NSHomeDirectory(), "/Applications", "/System/Applications"]
        let scopes = roots.flatMap { ["-onlyin", $0] }
        let budget: TimeInterval = 4
        let result = try await processAdapter.run(executable: "/usr/bin/mdfind", arguments: ["-0"] + scopes + [query], currentDirectory: nil,
                                                 environment: nil, standardInput: nil,
                                                 timeoutSeconds: budget - now().timeIntervalSince(started))
        let partial = result.timedOut || result.stdoutTruncated
        let paths = result.stdout.split(separator: "\0", omittingEmptySubsequences: false)
            .dropLast()
            .map(String.init)
            .filter { !$0.isEmpty }
            .filter { MacControlSensitivePathFence.reason(forPath: $0) == nil }
            .prefix(limit)
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        let files: [JSONValue] = paths.map { path in
            let dates = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey, .addedToDirectoryDateKey])
            return .object(["path": .string(path),
                "modified_at": dates?.contentModificationDate.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null,
                "added_at": dates?.addedToDirectoryDate.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null])
        }
        var output: [String: JSONValue] = [
            "query": .string(query),
            "matched_by": .string("query"),
            "searched": .array(roots.map(JSONValue.string)),
            "results": .array(paths.map { .string($0) }),
            "files": .array(files),
            "count": .int(Int64(paths.count)),
            "partial": .bool(partial),
            "stdout_truncated": .bool(result.stdoutTruncated),
            "stderr_truncated": .bool(result.stderrTruncated),
        ]
        if partial {
            let detail = result.timedOut ? "Spotlight was still searching at \(Int(budget)) s; these are the matches so far. "
                : "Spotlight reached the output limit; these are the complete matches that were captured. "
            output["lever"] = .string(detail
                + "Ask again with more of the name, or list the folder it lives in with files.list {path}.")
        }
        return MacControlResult(
            ok: result.timedOut || result.exitCode == 0,
            action: "spotlight",
            output: .object(output),
            error: result.timedOut || result.exitCode == 0 ? nil : "mdfind exit \(result.exitCode) stderr=\(result.stderr.prefix(200))",
            durationMs: durationMs
        )
    }
}
