import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `SwiftNativeMacControl+Spotlight.swift` | Bounded Spotlight file search and partial-result receipts |

extension SwiftNativeMacControl {
    func handleSpotlight(_ body: [String: JSONValue]) async throws -> MacControlResult {
        let query = body["query"]?.stringValue ?? body["q"]?.stringValue ?? ""
        if query.isEmpty {
            throw MacControlError.missingField("query")
        }
        let limit = max(1, min(body["limit"]?.integerValue.flatMap(Int.init(exactly:)) ?? 10, 200))
        let started = now()
        // Scope Spotlight to user files and app folders because a whole-disk query can exhaust the read budget.
        let roots = [NSHomeDirectory(), "/Applications", "/System/Applications"]
        let scopes = roots.flatMap { ["-onlyin", $0] }
        let budget: TimeInterval = 4
        let result = try await processAdapter.run(executable: "/usr/bin/mdfind", arguments: scopes + [query], currentDirectory: nil,
                                                 environment: nil, standardInput: nil,
                                                 timeoutSeconds: budget - now().timeIntervalSince(started))
        let partial = result.timedOut
        // A stopped search can end mid-line: only whole lines are paths.
        let whole = partial && !result.stdout.hasSuffix("\n")
            ? String(result.stdout[..<(result.stdout.lastIndex(of: "\n") ?? result.stdout.startIndex)]) : result.stdout
        let lines = whole
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map(String.init)
            .filter { !$0.isEmpty }
            // Consult the fence like the file handlers do — raw mdfind hits would otherwise leak paths file read/list refuse to touch.
            .filter { MacControlSensitivePathFence.reason(forPath: $0) == nil }
            .prefix(limit)
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        let files: [JSONValue] = lines.map { path in
            let dates = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey, .addedToDirectoryDateKey])
            return .object(["path": .string(path),
                "modified_at": dates?.contentModificationDate.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null,
                "added_at": dates?.addedToDirectoryDate.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null])
        }
        var output: [String: JSONValue] = [
            "query": .string(query),
            "matched_by": .string("query"),
            "searched": .array(roots.map(JSONValue.string)),
            "results": .array(lines.map { .string($0) }),
            "files": .array(files),
            "count": .int(Int64(lines.count)),
            "partial": .bool(partial),
            "stdout_truncated": .bool(result.stdoutTruncated),
            "stderr_truncated": .bool(result.stderrTruncated),
        ]
        if partial {
            output["lever"] = .string("Spotlight was still searching at \(Int(budget)) s; these are the matches so far. "
                + "Ask again with more of the name, or list the folder it lives in with files.list {path}.")
        }
        return MacControlResult(
            ok: partial || result.exitCode == 0,
            action: "spotlight",
            output: .object(output),
            error: partial || result.exitCode == 0 ? nil : "mdfind exit \(result.exitCode) stderr=\(result.stderr.prefix(200))",
            durationMs: durationMs
        )
    }
}
