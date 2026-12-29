import Foundation
import PersistenceCore
// Blueprint: | `ClaudeSessions+Tasks.swift` | Claude's stream and transcript identify background launches by tool use and task, and the notification that starts their reporting turn. With a report address, only the turn that heard the job leaves work that is the job's |

extension ClaudeSessions {
    struct TaskNotice {
        let id: String
        let tool: String?
        let status: String?
        let output: String?
        let exit: String?

        init?(_ row: Fields) {
            guard row["type"] == .string("user") || row["type"] == .string("attachment") else { return nil }
            let source = row["attachment"]?.objectValue ?? row
            let origin = source["origin"]?.objectValue
            guard origin?["kind"] == .string("task-notification") || source["commandMode"] == .string("task-notification")
                    || row["isMeta"] == .bool(true) && origin == nil else { return nil }
            let body = Sources.words(source["prompt"] ?? row["message"]?.objectValue?["content"]) ?? ""
            func field(_ key: String) -> String? {
                guard let start = body.range(of: "<" + key + ">")?.upperBound,
                      let end = body[start...].range(of: "</" + key + ">")?.lowerBound else { return nil }
                return String(body[start..<end])
            }
            guard let id = origin?["taskId"]?.nonblankString ?? field("task-id") else { return nil }
            self.id = id
            tool = field("tool-use-id")
            status = field("status") ?? origin?["status"]?.stringValue
            output = field("result") ?? field("output") ?? field("summary")
            exit = field("exit-code")
        }
    }

    struct Tasks {
        private(set) var work: AgentJob.Background
        private var tools: [String: AgentJob.Background.Kind] = [:]
        private var commands: [String: String] = [:]
        private var background = Set<String>()
        private var launched: [String: String] = [:]
        private var notified = Set<String>()
        private(set) var between = false
        private let addressed: Bool

        init(_ earlier: AgentJob.Background? = nil, addressed: Bool = false) {
            work = earlier ?? .init()
            self.addressed = addressed
        }

        mutating func endedTurn() -> Bool {
            work.turnEnded()
            between = !work.pending.isEmpty
            work.awaitingReport = between
            return !between
        }

        mutating func observe(_ row: Fields) -> Bool {
            let role = row["type"]?.stringValue
            let content = row["message"]?.objectValue?["content"]
            if role == "system", let id = row["task_id"]?.nonblankString {
                if row["subtype"] == .string("task_notification") {
                    return notice(id, tool: row["tool_use_id"]?.nonblankString, status: row["status"]?.stringValue, fields: row, output: row["output"]?.stringValue ?? row["summary"]?.stringValue)
                }
                if row["subtype"] == .string("task_started"), !between {
                    let key = row["tool_use_id"]?.nonblankString
                    let kind: AgentJob.Background.Kind = row["task_type"] == .string("local_agent") ? .helper : .task
                    start(id, tool: key, kind: key.flatMap { tools[$0] } ?? kind)
                }
            }
            if let task = TaskNotice(row) {
                let source = row["attachment"]?.objectValue ?? row
                var fields = source["origin"]?.objectValue ?? [:]
                if let code = task.exit { fields["exitCode"] = .string(code) }
                let output = task.output ?? fields["output"]?.stringValue ?? fields["summary"]?.stringValue
                let ours = notice(task.id, tool: task.tool, status: task.status, fields: fields, output: output)
                if ours, let session = SessionStory.identifier(row["sessionId"]), let turn = SessionStory.identifier(row["uuid"]) {
                    work.reporting(turn, in: session)
                }
                return ours
            }
            guard !between else { return false }
            let blocks = JSONValue.objectArray(content)
            if role == "assistant" {
                for block in blocks where block["type"] == .string("tool_use") {
                    guard let key = block["id"]?.nonblankString else { continue }
                    if block["input"]?.objectValue?["run_in_background"] == .bool(true) { background.insert(key) }
                    switch block["name"]?.stringValue {
                    case "Task", "Agent": tools[key] = .helper
                    case "Bash", "PowerShell":
                        tools[key] = .command
                        commands[key] = block["input"]?.objectValue?["command"]?.nonblankString
                    default: break
                    }
                }
            } else if role == "user" {
                let results = blocks.filter { $0["type"] == .string("tool_result") }
                for result in results {
                    guard let key = result["tool_use_id"]?.nonblankString, let kind = tools[key],
                          result["is_error"] != .bool(true) else { continue }
                    let data = results.count == 1 ? (row["toolUseResult"] ?? row["tool_use_result"])?.objectValue : nil
                    if let id = data?["backgroundTaskId"]?.nonblankString {
                        start(id, tool: key, kind: kind)
                    } else if data?["status"] == .string("async_launched") || data?["isAsync"] == .bool(true) {
                        start(data?["agentId"]?.nonblankString ?? key, tool: key, kind: kind)
                    } else if data?["status"] == .string("completed"), let id = launched[key] {
                        _ = notice(id, tool: key, status: "completed", fields: data ?? [:], output: Sources.words(result["content"]))
                    } else if background.contains(key), launched[key] == nil, data?["status"] != .string("completed") {
                        start(key, tool: key, kind: kind)
                    }
                }
            }
            return false
        }

        private mutating func start(_ id: String, tool: String?, kind: AgentJob.Background.Kind) {
            guard !addressed || work.turnEndedAt == nil || work.pending[id] != nil || work.findings?[id] != nil,
                  !notified.contains(id), tool.map({ !notified.contains($0) }) != false else { return }
            if let tool {
                work.pending.removeValue(forKey: tool)
                if let old = launched[tool] { work.pending.removeValue(forKey: old) }
                launched[tool] = id
            }
            work.pending[id] = kind
        }

        private mutating func notice(_ id: String, tool: String?, status: String?, fields: Fields, output: String?) -> Bool {
            guard let status, ["completed", "failed", "killed", "stopped"].contains(status) else { return false }
            let key = tool.flatMap { launched[$0] }
            guard let kind = work.pending.removeValue(forKey: id)
                ?? tool.flatMap({ key == $0 ? work.pending.removeValue(forKey: $0) : nil }) else { return false }
            let call = tool ?? launched.first { $0.value == id }?.key
            work.finished(id, kind: kind, command: call.flatMap { commands[$0] }, status: status, fields: fields, output: output)
            notified.insert(id)
            if let tool { notified.insert(tool) }
            between = false
            work.awaitingReport = true
            return true
        }
    }
}
