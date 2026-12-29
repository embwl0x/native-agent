import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import Synchronization
// Blueprint: | `JobDoorACP.swift` | `ACPJobDoor`: one ACP session in the job's folder, its attempt claimed as the session opens, a stop confirmed only by the prompt's own answer and a denial kept apart from it, what it had said kept when it does not finish, with permission requests delegated to `JobDoorBroker` |

struct ACPJobDoor: JobRunner {
    let dataRoot: URL
    let launch: @Sendable (_ job: String, _ elevated: [String], _ executable: String, _ arguments: [String]) async throws -> [String]

    func serves(_ contact: AgentPeerContact) -> Bool { contact.transport == .acp && contact.ability == nil }

    func start(_ job: JobStart) async throws -> JobRun {
        let name = job.contact.name
        if let earlier = job.attempt.earlier, !earlier.interrupted {
            if Self.isGrok(job.contact) { return JobDoors.recorded(job) }
            throw JobRefusal("session \(job.session ?? "") gives no proof of how its earlier turn ended.")
        }
        let (_, row) = try JobDoors.recipe(job.contact)
        guard let line = row.acp else { throw JobRefusal("\(name)'s recipe has no host.acp; read it with agent.recipe. Nothing ran.") }
        guard let approved = job.contact.approvedACPExecutable, approved.isCurrent else {
            throw JobRefusal("\(name)'s approved program is missing, changed, or was never bound. Reconnect it (agent.connect) to approve it. Nothing ran.")
        }
        if let blocker = line.startupBlocker(installedVersion: approved.version) { throw JobRefusal(blocker) }
        let environment: [String: String]
        do { environment = try row.installation.launchEnvironment() }
        catch { throw JobRefusal("\(name)'s installation could not be read: \(error.localizedDescription). Nothing ran.") }
        guard let candidate = job.folder ?? job.contact.acpWorkingDirectory.map({ URL(fileURLWithPath: $0, isDirectory: true) }) else {
            throw JobRefusal("\(name) has no approved starting folder and the job has none. Reconnect it, or pass where. Nothing ran.")
        }
        do { try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { throw JobRefusal("\(candidate.path) could not be made: \(error.localizedDescription). Nothing ran.") }
        let checked = await AgentJobs.place(.string(candidate.path), dataRoot: dataRoot)
        guard let place = try checked.get() else { throw JobRefusal("No job folder was checked. Nothing ran.") }
        let folder = URL(fileURLWithPath: place.path, isDirectory: true)
        let command = try await launch(job.job, job.elevated, approved.path, line.arguments)
        let client = AgentACPClient(dataRoot: dataRoot)
        return JobDoors.open(job, run: JobDoorRun { await client.close() }) { out, run in
            await drive(job, client: client, command: command, line: line, approved: approved, environment: environment, folder: folder, out: out, run: run)
        }
    }

    private func drive(_ job: JobStart, client: AgentACPClient, command: [String], line: AgentHostACP, approved: AgentACPExecutable,
                       environment: [String: String], folder: URL, out: JobDoorOut, run: JobDoorRun) async {
        let name = job.contact.name
        let resuming = job.attempt.earlier == nil ? nil : job.session
        let outcome: JobOutcome, said = Mutex("")
        let grok = Self.isGrok(job.contact), tasks = Mutex(GrokTasks())
        do {
            let reply = try await client.turn(executable: command[0], arguments: Array(command.dropFirst()), directory: folder, environment: environment,
                message: job.attempt.words, peerCredential: "", mcpServers: [], line: line,
                conversationID: resuming, approvedExecutable: approved,
                permission: { request in
                    out.send(.accepted)
                    return await JobDoorBroker.verdict(Self.ask(request), job: job, cwd: folder, out: out, run: run, dataRoot: dataRoot)
                },
                update: { event in
                    out.send(.accepted)
                    if grok, let fields = event.objectValue {
                        let change = tasks.withLock { tasks -> AgentJob.Background? in
                            let before = tasks.work
                            tasks.observe(fields)
                            return before != tasks.work ? tasks.work : nil
                        }
                        if let change {
                            do { try change.record(job.job, attempt: job.attempt.id, store: job.attempt.store) }
                            catch { AgentJobs.unkept(job.job, "record Grok background work", error) }
                        }
                    }
                    if let words = Self.said(event) { said.withLock { $0 = words } }
                    if let note = Self.note(event) { out.send(.working(note: note, theirs: true)) }
                },
                sessionOpened: { session, _ in
                    try run.leaving { try job.attempt.claim(after: job.attempt.earlier?.id ?? "start", session: session) }
                    run.begun { if await !client.requestCancel(), await !client.delivered { await client.close() } }
                    out.send(.working(note: "Working in \(folder.path)."))
                })
            out.send(.accepted)
            if reply.ending != .endTurn, let partial = JobDeliverable.partial(reply.text, model: reply.model) { out.send(.deliverable(partial)) }
            var ending = AgentJobs.SendEnding(.finished, answer: reply.text.isEmpty ? nil : reply.text)
            if grok, reply.ending == .endTurn {
                var observed = tasks.withLock { $0 }
                let result = observed.endTurn(reply.text)
                try observed.work.record(job.job, attempt: job.attempt.id, store: job.attempt.store)
                guard let result else {
                    await JobDoors.finishRecord(job, out: out, close: { await client.close() })
                    return
                }
                ending = result
            }
            switch reply.ending {
            case .endTurn:
                if ending.outcome == .finished {
                    outcome = await JobDoors.deliver(job, report: ending.answer, model: reply.model, out: out)
                } else {
                    if let partial = JobDeliverable.partial(ending.answer, model: reply.model) { out.send(.deliverable(partial)) }
                    outcome = ending.outcome
                }
            case .cancelled where !run.halted: outcome = .stopped("\(name) cancelled its turn")
            case .cancelled: outcome = .interrupted("\(name) confirmed its turn was cancelled.")
            case .permissionDenied where run.halted && reply.peerEnding == .cancelled:
                outcome = .unknown("\(name)'s turn was denied a permission and asked to stop, and its answer does not say which ended it.", lost: .ambiguous)
            case .refusal: outcome = .failed("\(name) refused the job")
            case .maxTokens, .maxTurnRequests, .permissionDenied, .readback:
                outcome = .failed("\(name)'s turn ended without completion: \(reply.ending.rawValue)")
            }
        } catch {
            if let partial = JobDeliverable.partial(said.withLock { $0 }, model: nil) { out.send(.deliverable(partial)) }
            let refused = await !client.delivered || (error as? AgentACPClient.Failure) == .signInRequired
            outcome = JobDoors.unended((error as? AgentACPClient.Failure)?.localizedDescription ?? error.localizedDescription,
                                       job: job, run: run, refused: refused)
        }
        await client.close()
        if grok, case .unknown = outcome, !run.halted {
            await JobDoors.finishRecord(job, out: out)
        } else { out.send(.ended(outcome)) }
    }

    static func ask(_ request: JSONValue) -> JobAsk {
        let call = request.objectValue?["toolCall"]?.objectValue ?? [:]
        let title = call["title"]?.stringValue ?? call["kind"]?.stringValue ?? "a tool call"
        let located = (call["locations"]?.arrayValue ?? []).compactMap { $0.objectValue?["path"]?.stringValue }
        let diffed = (call["content"]?.arrayValue ?? []).compactMap { item -> String? in
            guard let item = item.objectValue, item["type"]?.stringValue == "diff" else { return nil }
            return item["path"]?.stringValue
        }
        let paths = located + diffed.filter { !located.contains($0) }
        let kind: JobAsk.Kind = switch call["kind"]?.stringValue {
        case "read"?, "search"?, "think"?: .read
        case "edit"?: .write
        case "fetch"?: .network
        default: .other
        }
        return JobAsk(kind: kind, paths: paths, title: title, request: request)
    }

    static func said(_ event: JSONValue) -> String? {
        let update = event.objectValue ?? [:]
        guard update["sessionUpdate"] == .string("agent_message_chunk") else { return nil }
        return update["content"]?.objectValue?["text"]?.stringValue
    }

    static func note(_ event: JSONValue) -> String? {
        let update = event.objectValue ?? [:]
        switch update["sessionUpdate"]?.stringValue {
        case "tool_call"?: return update["title"]?.stringValue
        case "plan"?:
            let steps = (update["entries"]?.arrayValue ?? []).compactMap(\.objectValue)
            let current = steps.first { $0["status"]?.stringValue == "in_progress" } ?? steps.first { $0["status"]?.stringValue == "pending" }
            return current?["content"]?.stringValue.map { "Plan: " + $0 }
        default: return nil
        }
    }
}
