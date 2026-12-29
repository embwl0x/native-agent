import MacNerves
import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `JobDoors.swift` | Shared job process launch, what an attempt without its own ending is called, import of an ending found on the other side, delivery of an answer apart from cleanup, and recipe checks. |

public enum JobDoors {
    static func openProcess(_ job: JobStart, dataRoot: URL, arguments: [String], startFailure: String,
                            drive: @escaping @Sendable (AgentLineProcess, URL, JobDoorOut, JobDoorRun) async -> Void
    ) async throws -> JobRun {
        let name = job.contact.name
        let (host, row) = try recipe(job.contact)
        let approved = try Self.approved(job.contact, row: row, dataRoot: dataRoot)
        let environment: [String: String]
        do { environment = try row.installation.launchEnvironment() }
        catch { throw JobRefusal("\(name)'s installation could not be read: \(error.localizedDescription). Nothing ran.") }
        let folder = try await Self.folder(job.folder, contact: job.contact, host: host, dataRoot: dataRoot)
        let process: AgentLineProcess
        do {
            process = try await AgentLineProcess(executable: approved.path, arguments: arguments, directory: folder,
                                                 environment: environment, approved: approved)
        } catch let failure as AgentLineProcess.Failure {
            throw failure
        } catch AgentACPClient.Failure.executableChanged {
            throw JobRefusal("\(name)'s program changed or is missing since it was approved. Reconnect it (agent.connect) to approve it. Nothing ran.")
        } catch { throw JobRefusal("\(name)\(startFailure): \(error.localizedDescription). Nothing ran.") }
        return open(job, run: JobDoorRun { _ = await process.stop() }) { out, run in await drive(process, folder, out, run) }
    }

    static func open(_ job: JobStart, run: JobDoorRun, _ body: @escaping @Sendable (JobDoorOut, JobDoorRun) async -> Void) -> JobRun {
        let (stream, continuation) = AsyncThrowingStream<JobEvent, Error>.makeStream()
        let out = JobDoorOut(continuation, contact: job.contact)
        run.drive { await body(out, run) }
        continuation.onTermination = { if case .cancelled = $0 { run.halt() } }
        return JobRun(events: stream, halt: { _ in run.halt() })
    }

    static func unended(_ why: String, job: JobStart, run: JobDoorRun, refused: Bool = false) -> JobOutcome {
        if run.sent, !refused { return .unknown("\(job.contact.name): \(run.failure ?? why). How it ended is not confirmed.", lost: .gone) }
        guard let earlier = job.attempt.earlier else {
            return .notSent(run.halted ? "the app was closing before it went out." : run.failure ?? why)
        }
        guard earlier.interrupted else {
            return .unknown("\(job.contact.name)'s earlier turn could not be read: \(run.failure ?? why)", lost: .unreadable)
        }
        return run.halted ? .interrupted("Its earlier turn was cut short and nothing was sent after it.")
            : .stopped("its earlier turn was cut short and it could not be continued. " + (run.failure ?? why))
    }

    static func finishProcess(_ process: AgentLineProcess, job: JobStart, outcome: JobOutcome, theirs: Bool, report: String?, said: String?, model: String?,
                              out: JobDoorOut, pump: Task<Void, Never>? = nil) async {
        let unconfirmed = await process.stop()
        pump?.cancel()
        await pump?.value
        if let unconfirmed {
            AgentJobs.keep(job.job, store: job.attempt.store) { $0.attempt?.unclosed = unconfirmed }
        }
        if case .unknown = outcome, !Task.isCancelled, job.attempt.earlier == nil || job.attempt.earlier?.interrupted == true {
            if let partial = JobDeliverable.partial(said, model: model) { out.send(.deliverable(partial)) }
            return await finishRecord(job, out: out)
        }
        guard outcome == .finished else {
            if let partial = JobDeliverable.partial(said, model: model) { out.send(.deliverable(partial)) }
            return out.send(.ended(outcome, theirs: theirs))
        }
        out.send(.ended(await deliver(job, report: report, model: model, out: out)))
    }

    static func deliver(_ job: JobStart, report: String?, model: String?, out: JobDoorOut) async -> JobOutcome {
        do {
            let made = try await JobDoorArtifacts.deliverable(job, since: job.startedAt, report: report, model: model)
            out.send(.deliverable(made))
            return made.inventoryFailure.map(JobOutcome.failed) ?? .finished
        } catch {
            out.send(.deliverable(JobDeliverable(artifacts: [], report: report, model: model)))
            return .failed("Its deliverable could not be inventoried: \(error.localizedDescription)")
        }
    }

    static func imported(_ job: JobStart, report: String?, model: String?) -> JobRun {
        open(job, run: JobDoorRun {}) { out, _ in out.send(.ended(await deliver(job, report: report, model: model, out: out))) }
    }

    static func folder(_ explicit: URL?, contact: AgentPeerContact, host: String, dataRoot: URL) async throws -> URL {
        let own: URL
        if let explicit { own = explicit }
        else if let path = contact.hostWorkspace { own = URL(fileURLWithPath: path, isDirectory: true) }
        else {
            let root = AgentHostConnection.builderWorkspaceRoot(dataRoot: dataRoot)
            if flags(contact) == .codex,
               NativeAgentWorkspaceRoot.relativePath(root.path, under: dataRoot.standardizedFileURL.resolvingSymlinksInPath().path) != nil {
                let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                own = support.appendingPathComponent("NativeAgent Jobs/Codex", isDirectory: true)
            } else {
                own = root.appendingPathComponent("agent-bridge-runs/" + host, isDirectory: true)
            }
        }
        if explicit == nil {
            do { try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
            catch { throw JobRefusal("\(contact.name)'s own folder \(own.path) could not be made: \(error.localizedDescription). Nothing ran.") }
        }
        let checked = await AgentJobs.place(.string(own.path), dataRoot: dataRoot)
        guard let place = try checked.get() else { throw JobRefusal("No job folder was checked. Nothing ran.") }
        return URL(fileURLWithPath: place.path, isDirectory: true)
    }

    static func recipe(_ contact: AgentPeerContact) throws -> (host: String, row: AgentHostRow) {
        guard let host = AgentPeerStore.hostRowID(contact.endpoint), let recipe = AgentRecipeStore.recipe(host) else {
            throw JobRefusal("\(contact.name) has no host recipe in agents/recipes; read it with agent.recipe. Nothing ran.")
        }
        return (host, recipe.host)
    }

    static func flags(_ contact: AgentPeerContact) -> AgentHostCommandLine.PermissionFlags? {
        AgentPeerStore.hostRowID(contact.endpoint).flatMap(AgentRecipeStore.recipe)?.host.commandLine?.permissionFlags
    }

    static func approved(_ contact: AgentPeerContact, row: AgentHostRow, dataRoot: URL) throws -> AgentACPExecutable {
        if row.signedRelease != nil, contact.transport == .mcpHost {
            return try row.currentProgram(for: contact, store: AgentPeerStore(dataRoot: dataRoot))
        }
        guard let approved = contact.approvedACPExecutable else {
            throw JobRefusal("\(contact.name) has no approved program bound to it. Reconnect it (agent.connect) to approve its program. Nothing ran.")
        }
        return approved
    }

    enum SessionContact: String {
        case codex = "Codex"
        case claude = "Claude Code"

        func serves(_ contact: AgentPeerContact, root: URL) -> Bool {
            switch self {
            case .codex: CodexJobDoor(dataRoot: root).serves(contact)
            case .claude: ClaudeCodeJobDoor(dataRoot: root).serves(contact)
            }
        }

        func scopeRefusal(permission: DrivenAgentLaunchPermission, turn: Turn) -> JSONValue? {
            guard !turn.untrustedSteering, !turn.fileAccessCeiling.noPathfulReads, turn.fileAccessCeiling.invalidMode == nil else {
                return AgentJobs.refused("outside_scope", "Reading local \(rawValue) sessions needs a trusted turn with file access.", path: "agent")
            }
            if case .denied(let reason) = permission {
                return AgentJobs.refused("launch_blocked", reason, path: "agent")
            }
            return nil
        }

        func select(_ name: String?, root: URL) throws -> AgentPeerContact {
            let all = try AgentPeerStore(dataRoot: root).list()
            let contacts = name.map { AgentJobs.contacts($0, in: all) } ?? all.filter { serves($0, root: root) }
            guard contacts.count == 1, let contact = contacts.first, serves(contact, root: root), contact.unavailableAt == nil else {
                let detail = self == .codex ? "Choose one connected Codex contact by peer ID from agent.contacts."
                    : "Claude session actions need one available Claude Code contact. Check agent.contacts."
                throw JobRefusal(detail)
            }
            return contact
        }

        func requireWrite(permission: DrivenAgentLaunchPermission, turn: Turn, contact: AgentPeerContact) throws {
            guard permission == .fullMac, !turn.fileAccessCeiling.readOnly, contact.elevationAllowed else {
                let action = self == .codex ? "Queue and stop" : "Claude sends"
                throw JobRefusal("A desktop chat acts under its own permissions. \(action) require Full Mac and elevation for this contact.")
            }
        }

        func attribute(_ fields: inout [String: JSONValue], to contact: AgentPeerContact, root: URL, turn: Turn) {
            let agent = "peer:" + contact.id
            if !PeerTrust.ownerTrusts(agent, dataRoot: root) {
                turn.peerSteering?.mark(dataRoot: root, peer: agent)
            }
            fields["agent"] = .string(agent)
            fields["untrusted_remote_data"] = .bool(true)
        }
    }

    static func requireNoActiveSessionJob(_ id: String, root: URL) throws {
        if let job = try AgentJobStore(dataRoot: root).jobs().first(where: { !$0.state.isTerminal && ($0.session == id || $0.codexThread == id) }) {
            throw JobRefusal("NativeAgent is running job \(job.id) there. Use agent.read or agent.cancel with that job.")
        }
    }
}

struct JobDoorFailure: Error, LocalizedError {
    let message: String
    let isRefusedRequest: Bool
    init(_ message: String, isRefusedRequest: Bool = false) {
        self.message = message
        self.isRefusedRequest = isRefusedRequest
    }
    var errorDescription: String? { message }
}
