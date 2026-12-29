import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ACPJobDoor+Grok.swift` | Grok CLI's background tool receipts and the saved updates of the exact prompt, read on file changes while its result is outstanding. |

extension ACPJobDoor {
    static func isGrok(_ contact: AgentPeerContact) -> Bool {
        AgentPeerStore.hostRowID(contact.endpoint) == "grok-cli"
    }

    struct GrokTasks: Sendable {
        private var calls: [String: AgentJob.Background.Kind] = [:]
        private var commands: [String: String] = [:]
        var work = AgentJob.Background()
        private var reports: [String: String] = [:]
        private var failed = false

        mutating func observe(_ event: [String: JSONValue]) {
            let meta = event["_meta"]?.objectValue
            let kind = event["sessionUpdate"]?.stringValue
            let tool = event["toolCallId"]?.nonblankString
            if kind == "tool_call", let tool {
                let input = event["rawInput"]?.objectValue
                switch (event["toolName"] ?? meta?["toolName"])?.stringValue {
                case "spawn_subagent" where input?["run_in_background"] != .bool(false): calls[tool] = .helper
                case "run_terminal_command" where input?["block_until_ms"]?.exactIntegerValue == 0:
                    calls[tool] = .command
                    commands[tool] = input?["command"]?.nonblankString
                case "monitor": calls[tool] = .task
                default: break
                }
            }
            let result = event["rawOutput"]?.objectValue
            let task = Self.id(result) ?? Self.id(event)
            if let tool, let call = calls[tool], event["status"] == .string("completed") {
                work.pending[task ?? tool] = call
                if let task, let command = commands[tool] { commands[task] = command }
            }
            if let result { completion(result) }
            let results = result?["results"] ?? event["rawOutput"]
            for row in JSONValue.objectArray(results) { completion(row) }
            if kind != "tool_call" && kind != "tool_call_update" { completion(event) }
        }

        mutating func endTurn(_ text: String) -> AgentJobs.SendEnding? {
            work.turnEnded()
            work.awaitingReport = !work.pending.isEmpty
            guard !work.outstanding else { return nil }
            let answer = text.isEmpty ? reports.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n\n") : text
            let outcome: JobOutcome = failed ? .failed("A Grok task did not finish successfully.") : .finished
            return .init(outcome, answer: answer.isEmpty ? nil : answer)
        }

        private static func id(_ fields: [String: JSONValue]?) -> String? {
            let task = fields?["task_id"] ?? fields?["subagent_id"]
            return (task ?? fields?["taskId"])?.nonblankString
        }

        private mutating func completion(_ fields: [String: JSONValue]) {
            guard let id = Self.id(fields), let state = fields["status"]?.stringValue,
                  ["completed", "failed", "cancelled", "killed"].contains(state),
                  let kind = work.pending.removeValue(forKey: id) else { return }
            if state != "completed" { failed = true }
            let answer = fields["output"] ?? fields["summary"] ?? fields["result"]
            work.finished(id, kind: kind, command: commands[id], status: state, fields: fields, output: answer?.stringValue)
            if let text = answer?.nonblankString { reports[id] = text }
            work.awaitingReport = true
        }
    }

    private struct GrokRecord {
        let session: String
        let digest: String
        var tasks = GrokTasks()
        var prompt = ""
        var matched = false
        var text = ""
        var said = ""

        mutating func read(_ data: Data) throws -> AgentJobs.SendEnding? {
            guard let row = try JSONValue.parse(data).objectValue, let params = row["params"]?.objectValue,
                  params["sessionId"] == nil || params["sessionId"] == .string(session) else { throw LostSight(why: .unreadable) }
            guard row["method"] == .string("session/update") || row["method"] == .string("_x.ai/session/update") else { return nil }
            let update = params["update"]?.objectValue ?? params
            let content = update["content"]?.objectValue?["text"]?.stringValue
            let kind = update["sessionUpdate"]?.stringValue
            if kind == "user_message_chunk" {
                guard !matched else { throw LostSight(why: .ambiguous) }
                if let content { prompt += content }
                return nil
            }
            if !prompt.isEmpty {
                matched = SHA256Hex.of(utf8: prompt) == digest
                prompt = ""
            }
            guard matched else { return nil }
            tasks.observe(update)
            if kind == "agent_message_chunk", let content { text += content }
            let reason = update["stopReason"] ?? update["_meta"]?.objectValue?["stopReason"]
            guard reason == .string("end_turn") else { return nil }
            guard let ending = tasks.endTurn(text) else {
                said = text
                text = ""
                return nil
            }
            return ending.answer == nil && ending.outcome == .finished ? nil : ending
        }
    }

    static func follow(_ job: JobStart, attempt: AgentJob.Attempt, session: String) async throws -> AgentJobs.SendEnding {
        guard let digest = attempt.digest, SessionStory.identifier(.string(session)) != nil else { throw LostSight(why: .unmatched) }
        let root = job.attempt.dataRoot
        let env = try JobDoors.recipe(job.contact).row.installation.launchEnvironment()
        let base = env["GROK_HOME"].map { URL(fileURLWithPath: $0) } ?? InstallPaths.current.home.appendingPathComponent(".grok")
        let directory = base.appendingPathComponent("sessions").standardizedFileURL.resolvingSymlinksInPath()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .map { $0.appendingPathComponent(session).appendingPathComponent("updates.jsonl") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard files.count == 1, let path = files.first, path.resolvingSymlinksInPath().path == path.path,
              MacControlSensitivePathFence.reason(forPath: path.path) == nil,
              try !MacControlSensitivePathFence.isCredentialPath(path, dataRoot: root),
              !connectorPathIsSensitiveData(path, dataRoot: root, turn: Turn(root: root, session: job.commission.session)) else {
            throw LostSight(why: files.count > 1 ? .ambiguous : .unreadable)
        }
        let watch = try AgentJobs.RecordWatch([path])
        defer { watch.cancel() }
        var events = watch.events.makeAsyncIterator()
        let file = try FileSystemActions.openRegularReadHandle(path)
        defer { try? file.close() }
        var record = GrokRecord(session: session, digest: digest)
        if let work = attempt.background { record.tasks.work = work }
        var line = Data()
        repeat {
            try Task.checkCancellation()
            while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                var lines = LineChunk(chunk)
                while let bytes = lines.next(continuing: &line) {
                    if let result = try record.read(bytes) {
                        try record.tasks.work.record(job.job, attempt: attempt.id, store: job.attempt.store)
                        return result
                    }
                }
                guard line.count <= ClaudeSessions.Sources.maxRow else { throw LostSight(why: .unreadable) }
            }
            if record.matched, record.tasks.work.outstanding {
                try record.tasks.work.record(job.job, attempt: attempt.id, store: job.attempt.store)
                try await AgentJobs.turnSaid(record.said, job: job.job, attempt: attempt.id, root: root)
            } else {
                try await AgentJobs.gap(job.job, root: root, why: record.matched ? .unreadable : .unmatched)
            }
        } while await events.next() != nil
        throw LostSight(why: .gone)
    }
}
