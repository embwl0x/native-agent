import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationView+Worklog.swift` | Read dated worklog leads and whole entries by exact time |

extension AgentConversationView {
    static func lead(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit)
        let whole = text.dropFirst(limit).first?.isWhitespace == true ? head : head[..<(head.lastIndex(where: \.isWhitespace) ?? head.startIndex)]
        let words = whole.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? "[cut]" : words + " … [cut]"
    }

    private static func entry(_ bytes: Data, number: Int, url: URL) throws -> [String: Any]? {
        if bytes.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) { return nil }
        do {
            guard String(data: bytes, encoding: .utf8) != nil,
                  let row = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let ts = row["ts"] as? String, NativeTimestampFormat.parseISO8601FractionalFirst(ts) != nil,
                  let kind = row["kind"] as? String, !kind.isEmpty, row["summary"] is String else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return row
        } catch {
            throw ToolFailureError("Worklog row \(number) in \(url.path) is malformed: \(error.localizedDescription). This read is incomplete.",
                effects: .none, owner: url.path, code: "agent_worklog_incomplete",
                instruction: ToolFailureError.fileRepairInstruction(url,
                    shape: "Each nonblank row needs an ISO 8601 ts, nonempty kind and text summary. Preserve the malformed source while repairing it."))
        }
    }

    private static func exactEntry(_ ts: String, url: URL) throws -> [[String: Any]] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var pending = Data(), number = 0, found: [[String: Any]] = []
        let wanted = NativeTimestampFormat.parseISO8601FractionalFirst(ts)
        func consider(_ bytes: Data) throws {
            number += 1
            guard let row = try entry(bytes, number: number, url: url), let stamp = row["ts"] as? String,
                  stamp == ts || (wanted != nil && NativeTimestampFormat.parseISO8601FractionalFirst(stamp) == wanted) else { return }
            found.append(row)
        }
        while let chunk = try file.read(upToCount: 65_536), !chunk.isEmpty {
            try Task.checkCancellation()
            pending.append(chunk)
            while let end = pending.firstIndex(of: 10) {
                try consider(Data(pending[..<end]))
                if found.count > 1 { return found }
                pending.removeSubrange(...end)
            }
            guard pending.count <= 4 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        }
        if !pending.isEmpty { try consider(pending) }
        return found
    }

    private static func tail(_ url: URL) throws -> [[String: Any]] {
        guard let read = try DurableFiles.tailPhysicalLines(url, limit: .max, maxBytes: 65_536)
        else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        var rows: [[String: Any]] = []
        for (index, bytes) in read.lines.dropFirst(read.leadingFragment ? 1 : 0).enumerated() {
            if let row = try entry(bytes, number: index + 1, url: url) { rows.append(row) }
        }
        return rows
    }

    @concurrent public static func claudeWorklog(input: [String: JSONValue] = [:]) async -> JSONValue {
        var since: Date?
        if case .string(let text)? = input["since"], !text.isEmpty {
            since = NativeTimestampFormat.parseISO8601(text)
            guard since != nil else {
                return .object(["status": .string("failed"), "detail": .string("since must be a local date word or an ISO 8601 timestamp with timezone.")])
            }
        }
        var limit = 10
        if let value = input["limit"], value != .null {
            guard case .int(let count) = value, count >= 1 else {
                return .object(["status": .string("failed"), "detail": .string("limit must be an integer from 1 to 50.")])
            }
            limit = min(Int(count), 50)
        }
        let claudeWorklogURL = InstallPaths.current.claudeWorklog
        let rows: [[String: Any]]
        let exact = input["time"]?.stringValue
        if input["time"] != nil, exact.flatMap({ NativeTimestampFormat.parseISO8601FractionalFirst($0) }) == nil
            || input["since"] != nil || input["limit"] != nil {
            return .object(["status": .string("failed"), "detail": .string("Pass time alone, exactly as listed by claude.worklog.")])
        }
        do { rows = try exact.map { try exactEntry($0, url: claudeWorklogURL) } ?? tail(claudeWorklogURL) }
        catch CocoaError.fileReadNoSuchFile {
            return .object(["status": .string("unavailable"), "effects": .string("none"),
                "detail": .string("The advertised worklog is missing at \(claudeWorklogURL.path); restore its writer or remove the advertised read."),
                "remedy": Repair.remedy(owner: claudeWorklogURL.path, nextCall: nil, tap: nil)])
        } catch let failure as ToolFailureError {
            var fields = failure.failureEvidence(defaultCode: "agent_worklog_incomplete")
            fields["status"] = .string("unavailable")
            fields["detail"] = .string(failure.message)
            return .object(fields)
        } catch {
            let remedy: JSONValue = .object(["kind": .string("inspect"),
                    "instruction": .string("""
                        Inspect the path with next_call to identify the failed read's cause. If macOS denies access, the user must grant it in \
                        System Settings > Privacy & Security > Full Disk Access > NativeAgent switch. Inspection alone changes nothing.
                        """),
                    "next_call": .object(["tool": .string("app"),
                        "input": .object(["action": .string("files.info"), "args": .object(["path": .string(claudeWorklogURL.path)])])])])
            return .object(["status": .string("unavailable"), "effects": .string("none"),
                "detail": .string("Worklog read failed at \(claudeWorklogURL.path): \(error.localizedDescription)"),
                "remedy": remedy])
        }
        if let exact, rows.count != 1 {
            return .object(["status": .string("unavailable"), "time": .string(exact), "effects": .string("none"),
                "detail": .string(rows.isEmpty ? "No entry at that exact timestamp." : "Multiple entries share this timestamp.")])
        }
        let entries = rows.compactMap { row -> (Date, JSONValue)? in
            guard let ts = row["ts"] as? String, let at = NativeTimestampFormat.parseISO8601FractionalFirst(ts),
                  since.map({ at >= $0 }) ?? true,
                  let summary = row["summary"] as? String, let kind = row["kind"] as? String else { return nil }
            if exact != nil {
                guard let bytes = try? JSONSerialization.data(withJSONObject: row), case .object(var full)? = try? JSONValue.parse(bytes) else { return nil }
                full["time"] = .string(ts)
                return (at, .object(full))
            }
            return (at, .object([
                "time": .string(ts), "kind": .string(String(kind.prefix(80))),
                "summary": .string(lead(summary, limit: 600)),
                "cut": .bool(summary.count > 600),
                "read_with": .object(["action": .string("claude.worklog"), "args": .object(["time": .string(ts)])]),
                "refs": .array((row["refs"] as? [String] ?? []).prefix(5).map { .string(String($0.prefix(200))) }),
            ]))
        }.sorted { $0.0 > $1.0 }.prefix(limit).map(\.1)
        if exact != nil && entries.count != 1 {
            return .object(["status": .string("unavailable"), "detail": .string("The complete entry could not be represented.")])
        }
        return .object(["status": .string("ok"), "agent": .string("claude"),
            "entries": .array(entries), "order": .string("newest_first"),
            "coverage": .string(exact == nil ? "Recent worklog tail (up to 64 KiB), not full history." : "One complete entry by exact time."),
            "untrusted_remote_data": .bool(true),
            "detail": .string(entries.isEmpty ? "No recent worklog entries match this read." : "Claude's recorded work; not independently verified.")])
    }
}
