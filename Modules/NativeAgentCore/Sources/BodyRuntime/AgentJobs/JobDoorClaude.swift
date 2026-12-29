import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `JobDoorClaude.swift` | `ClaudeCodeJobDoor`: stream-json jobs in a session named by their attempt, an earlier attempt found by its own words after its own row before anything is sent again, an interruption named only by the turn's own evidence, and brokered stdio permission replies |

struct ClaudeCodeJobDoor: JobRunner {
    let dataRoot: URL

    func serves(_ contact: AgentPeerContact) -> Bool {
        contact.transport == .mcpHost && contact.ability == nil && JobDoors.flags(contact) == .claude
    }

    func start(_ job: JobStart) async throws -> JobRun {
        guard let earlier = job.attempt.earlier else {
            return try await open(job, session: job.attempt.id, after: "start", arguments: ["--session-id", job.attempt.id])
        }
        guard let session = job.session else { throw JobRefusal("its session was not saved.") }
        guard earlier.interrupted else { return JobDoors.recorded(job) }
        let sources = ClaudeSessions.Sources(home: InstallPaths.current.home, root: dataRoot,
                                             turn: Turn(root: dataRoot, session: job.commission.session))
        return try await open(job, session: session, after: sources.lastMarker(session), arguments: ["--resume", session])
    }

    static func arguments(_ envelope: AgentJob.Envelope) -> [String] {
        ["-p", "--output-format", "stream-json", "--verbose", "--input-format", "stream-json", "--restricted", "--strict-mcp-config",
         "--permission-mode", "manual", "--permission-prompts", "host", "--permission-prompt-tool", "stdio"]
            + (envelope.network ? [] : ["--disallowedTools", "WebSearch"])
    }

    private func open(_ job: JobStart, session: String, after: String, arguments: [String]) async throws -> JobRun {
        try await JobDoors.openProcess(job, dataRoot: dataRoot, arguments: Self.arguments(job.envelope) + arguments, startFailure: " could not start") {
            await drive(job, session: session, after: after, process: $0, folder: $1, out: $2, run: $3)
        }
    }

    private func drive(_ job: JobStart, session: String, after: String, process: AgentLineProcess, folder: URL, out: JobDoorOut,
                       run: JobDoorRun) async {
        let name = job.contact.name
        var opened = session, model: String?, report: String?, said: [String] = [], cut = false
        var tasks = ClaudeSessions.Tasks()
        var outcome: JobOutcome?, theirs = false
        var cause = "it exited before it reported a result"
        do {
            try await process.send(.object(["type": .string("control_request"), "request_id": .string("init-" + UUID().uuidString.lowercased()),
                                            "request": .object(["subtype": .string("initialize")])]))
            try run.leaving { try job.attempt.claim(after: after, session: session) }
            try await process.send(.object(["type": .string("user"), "session_id": .string("default"), "parent_tool_use_id": .null,
                "message": .object(["role": .string("user"), "content": .array([.object(["type": .string("text"),
                                                                                         "text": .string(job.attempt.words)])])])]))
            run.begun {
                try? await process.send(.object(["type": .string("control_request"), "request_id": .string("stop-" + UUID().uuidString.lowercased()),
                                                 "request": .object(["subtype": .string("interrupt")])]))
            }
            for try await message in process.lines {
                let fields = message.objectValue ?? [:]
                if fields["parent_tool_use_id"]?.nonblankString != nil, fields["type"] != .string("control_request"),
                   fields["type"] != .string("control_cancel_request") { continue }
                let before = tasks.work
                _ = tasks.observe(fields)
                if tasks.work != before { try tasks.work.record(job.job, attempt: job.attempt.id, store: job.attempt.store) }
                switch fields["type"]?.stringValue {
                case "system"? where fields["subtype"]?.stringValue == "init":
                    model = fields["model"]?.stringValue ?? model
                    if let id = fields["session_id"]?.nonblankString, id != opened {
                        opened = id
                        AgentJobs.keep(job.job, store: job.attempt.store) { $0.session = id }
                    }
                case "assistant"?:
                    if fields["session_id"] == .string(opened) { out.send(.accepted) }
                    for block in fields["message"]?.objectValue?["content"]?.arrayValue ?? [] {
                        let part = block.objectValue ?? [:]
                        if part["type"]?.stringValue == "text", let words = part["text"]?.nonblankString { said.append(words) }
                        if part["type"]?.stringValue == "tool_use", let tool = part["name"]?.stringValue {
                            out.send(.working(note: Self.note(tool, part["input"]?.objectValue ?? [:]), theirs: true))
                        }
                    }
                case "user"?:
                    if ClaudeSessions.interruption(fields["message"]?.objectValue?["content"]) { cut = true }
                case "control_request"?:
                    guard let id = fields["request_id"]?.stringValue else { continue }
                    let request = fields["request"]?.objectValue ?? [:]
                    try run.startAsk(.string(id)) {
                        await answer(id: id, request: request, process: process, job: job, folder: folder, out: out, run: run)
                    }
                case "control_cancel_request"?:
                    if let id = fields["request_id"]?.stringValue { run.withdrawAsk(.string(id)) }
                case "result"?:
                    if fields["session_id"] == .string(opened), let usage = fields["usage"]?.objectValue {
                        let measured = LLMUsage.fromAnthropic(usage.mapValues(\.foundationObject))
                        if !measured.isEmpty {
                            AgentJobs.keep(job.job, store: job.attempt.store) { row in
                                guard row.session == opened, row.attempt?.id == job.attempt.id else { return }
                                row.attempt?.usage = .init(input: measured.logicalInputTokens(), output: measured.outputTokens,
                                    read: measured.cacheReadInputTokens, created: measured.cacheCreationInputTokens)
                            }
                        }
                    }
                    guard fields["session_id"] == .string(opened) else { continue }
                    if fields["subtype"] == .string("success") { out.send(.accepted) }
                    let complete = tasks.endedTurn()
                    try tasks.work.record(job.job, attempt: job.attempt.id, store: job.attempt.store)
                    guard complete else {
                        if fields["subtype"] == .string("success") {
                            try await AgentJobs.turnSaid(fields["result"]?.stringValue, model: model, job: job.job, attempt: job.attempt.id, root: dataRoot)
                        }
                        continue
                    }
                    let text = fields["result"]?.stringValue
                    if fields["is_error"]?.boolValue == true || fields["subtype"]?.stringValue != "success" {
                        let errors = (fields["errors"]?.arrayValue ?? []).compactMap(\.stringValue).joined(separator: "; ")
                        if cut || fields["terminal_reason"]?.stringValue?.hasPrefix("aborted_") == true {
                            outcome = run.halted ? .interrupted("\(name) confirmed its turn was interrupted.") : .stopped("\(name)'s turn was interrupted")
                        } else if run.halted, text == nil, errors.isEmpty {
                            outcome = .unknown("\(name)'s turn ended as it was asked to stop, and its result does not say which ended it.", lost: .unreadable)
                        } else {
                            theirs = text != nil || !errors.isEmpty
                            outcome = .failed(text ?? (errors.isEmpty ? "it ended \(fields["subtype"]?.stringValue ?? "with an error")" : errors))
                        }
                    } else if let text {
                        report = text
                        outcome = .finished
                    } else {
                        outcome = .failed("\(name)'s success result contains no final report")
                    }
                default: break
                }
                if outcome != nil { break }
            }
        } catch { cause = error.localizedDescription }
        await run.cancelAndJoinAsks()
        await JobDoors.finishProcess(process, job: job, outcome: outcome ?? JobDoors.unended(cause, job: job, run: run),
                                     theirs: theirs, report: report, said: said.joined(separator: "\n\n"), model: model, out: out)
    }

    static func note(_ tool: String, _ input: [String: JSONValue]) -> String {
        let target = ["file_path", "notebook_path", "path", "pattern", "query", "url"].lazy.compactMap { input[$0]?.stringValue }.first
        return tool + (target.map { ": " + String($0.prefix(160)) } ?? "")
    }

    static func ask(_ tool: String, _ input: [String: JSONValue], request: JSONValue) -> JobAsk {
        let target = ["file_path", "notebook_path"].lazy.compactMap { input[$0]?.stringValue }.first
        switch tool {
        case "Write", "Edit", "MultiEdit", "NotebookEdit":
            return JobAsk(kind: .write, paths: target.map { [$0] } ?? [], title: "\(tool) \(target ?? "a file it did not name")", request: request)
        case "Read", "Glob", "Grep", "LS", "NotebookRead", "TodoWrite", "Task", "Agent":
            return JobAsk(kind: .read, paths: [], title: note(tool, input), request: request)
        case "WebSearch", "WebFetch":
            return JobAsk(kind: .network, paths: [], title: note(tool, input), request: request)
        default:
            if input.count == 1, let host = input["host"]?.stringValue {
                return JobAsk(kind: .network, paths: [], title: "reach \(host)", request: request)
            }
            return JobAsk(kind: .other, paths: [], title: note(tool, input), request: request)
        }
    }

    private func answer(id: String, request: [String: JSONValue], process: AgentLineProcess, job: JobStart, folder: URL,
                        out: JobDoorOut, run: JobDoorRun) async {
        var verdict: AgentACPClient.PermissionVerdict?
        let response: JSONValue
        if request["subtype"]?.stringValue == "can_use_tool", let tool = request["tool_name"]?.stringValue {
            let input = request["input"]?.objectValue ?? [:]
            let decision: JSONValue
            if request["requires_user_interaction"]?.boolValue == true {
                decision = .object(["behavior": .string("deny"),
                    "message": .string("Nobody answers questions during a job. Decide, and say in your final answer what you assumed.")])
            } else {
                let ask = Self.ask(tool, input, request: .object(request))
                let resolved = await JobDoorBroker.verdict(ask, job: job, cwd: folder, out: out, run: run, dataRoot: dataRoot)
                verdict = resolved
                decision = resolved.allowed ? .object(["behavior": .string("allow"), "updatedInput": .object(input)])
                    : .object(["behavior": .string("deny"), "message": .string("Not allowed: outside this job's reach.")])
            }
            response = .object(["subtype": .string("success"), "request_id": .string(id), "response": decision])
        } else {
            response = .object(["subtype": .string("error"), "request_id": .string(id),
                                "error": .string("This host does not serve \(request["subtype"]?.stringValue ?? "that request") during a job.")])
        }
        do {
            try await AgentACPApproval.sendReply(verdict) {
                try await process.send(.object(["type": .string("control_response"), "response": response]))
            }
        }
        catch is CancellationError where Task.isCancelled { return }
        catch { run.fail(JobDoorFailure("Its permission request \(id) could not be answered: \(error.localizedDescription).")) }
    }
}
