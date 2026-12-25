import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MacNerves
// Blueprint: | `AgentConversationView+Worklog.swift` | Read dated leads and whole entries by exact time from the worklog a contact's own recipe names |

extension AgentConversationView {
    static func lead(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let words = TextBoundary.words(text.prefix(limit), requireWhole: true).trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func tail(_ url: URL, bytes: Int) throws -> [[String: Any]] {
        guard let read = try DurableFiles.tailPhysicalLines(url, limit: .max, maxBytes: bytes)
        else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        var rows: [[String: Any]] = []
        for (index, line) in read.lines.dropFirst(read.leadingFragment ? 1 : 0).enumerated() {
            if let row = try entry(line, number: index + 1, url: url) { rows.append(row) }
        }
        return rows
    }

    static func worklog(dataRoot: URL) throws -> (writer: AgentPeerContact, file: URL)? {
        guard let roster = try AgentPeerStore(dataRoot: dataRoot).rosterIfPresent() else { return nil }
        for peer in roster.peers where peer.unavailableAt == nil {
            guard let file = peer.worklog(host: peer.recipeID(recipes: roster.recipes).flatMap { roster.recipes.hostsByID[$0] }) else { continue }
            guard MacControlSensitivePathFence.reason(forPath: file.path) == nil,
                  try !MacControlSensitivePathFence.isCredentialPath(file, dataRoot: dataRoot) else {
                throw ToolFailureError("The worklog \(peer.name)'s recipe names is a protected path.", effects: .none)
            }
            return (peer, file)
        }
        return nil
    }

    @concurrent public static func claudeWorklog(dataRoot: URL, input: [String: JSONValue] = [:], reach: Reach = .mind) async throws -> JSONValue {
        var since: Date?
        if case .string(let text)? = input["since"], !text.isEmpty {
            since = NativeTimestampFormat.parseISO8601(text)
            guard since != nil else {
                return .object(["status": .string("failed"), "detail": .string("since must be a local date word or an ISO 8601 timestamp with timezone.")])
            }
        }
        var asked: Int?
        if let value = input["limit"], value != .null {
            guard case .int(let count) = value, count >= 1 else {
                return .object(["status": .string("failed"), "detail": .string("limit must be an integer from 1 to 50.")])
            }
            asked = Int(exactly: count)
        }
        let limit = reach.rows(asked, usual: 10, most: 50)
        let writer: AgentPeerContact, claudeWorklogURL: URL
        do {
            guard let named = try worklog(dataRoot: dataRoot) else {
                return .object(["status": .string("unavailable"), "reason": .string("no_worklog"), "effects": .string("none"),
                    "detail": .string("No connected Claude Code contact's recipe names a worklog. Its host.worklog, saved with agent.recipe_write, is the file it writes.")])
            }
            (writer, claudeWorklogURL) = named
        } catch {
            return .object(["status": .string("unavailable"), "effects": .string("none"),
                "detail": .string("Where the worklog is could not be read: " + error.localizedDescription)])
        }
        let rows: [[String: Any]]
        let exact = input["time"]?.stringValue
        if input["time"] != nil, exact.flatMap({ NativeTimestampFormat.parseISO8601FractionalFirst($0) }) == nil
            || input["since"] != nil || input["limit"] != nil {
            return .object(["status": .string("failed"), "detail": .string("Pass time alone, exactly as listed by claude.worklog.")])
        }
        do { rows = try exact.map { try exactEntry($0, url: claudeWorklogURL) } ?? tail(claudeWorklogURL, bytes: reach.bytes(65_536)) }
        catch CocoaError.fileReadNoSuchFile {
            return .object(["status": .string("unavailable"), "effects": .string("none"),
                "detail": .string("The worklog \(writer.name)'s recipe names is missing at \(claudeWorklogURL.path); restore its writer or correct host.worklog."),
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
        if exact != nil {
            guard let row = rows.first, let bytes = try? JSONSerialization.data(withJSONObject: row), let whole = try? JSONValue.parse(bytes) else {
                return .object(["status": .string("unavailable"), "detail": .string("The complete entry could not be represented.")])
            }
            return try WorklogRead(entry: whole, hasMore: false, agent: "peer:" + writer.id).answer(status: "ok")
        }
        let found = rows.compactMap { row -> (at: Date, entry: WorklogRead.Entry)? in
            guard let ts = row["ts"] as? String, let at = NativeTimestampFormat.parseISO8601FractionalFirst(ts),
                  since.map({ at >= $0 }) ?? true,
                  let summary = row["summary"] as? String, let kind = row["kind"] as? String else { return nil }
            let refs = (row["refs"] as? [String] ?? []).prefix(5).map { String($0.prefix(200)) }
            return (at, .init(time: ts, summary: lead(summary, limit: 600), kind: String(kind.prefix(80)), cut: summary.count > 600 ? true : nil,
                              refs: refs.isEmpty ? nil : refs, readWith: ActionCall(action: "claude.worklog", args: ["time": .string(ts)])))
        }.sorted { $0.at > $1.at }
        var spent = 0
        let entries = try reach.told(found.prefix(limit), spent: &spent) { $0.entry }
        return try WorklogRead(entries: entries, hasMore: entries.count < found.count, detail: entries.isEmpty ? "No recent worklog entries match this read." : nil,
            coverage: "The newest \(reach.bytes(65_536) / 1_024) KiB of the worklog at most; time opens an older entry.",
            agent: "peer:" + writer.id).answer(status: "ok")
    }
}
