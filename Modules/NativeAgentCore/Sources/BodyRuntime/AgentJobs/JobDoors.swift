import MacNerves
import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `JobDoors.swift` | Shared job process launch, stop, terminal settlement and recipe checks. |

public enum JobDoors {
    static func openProcess(_ job: JobStart, resuming: String?, dataRoot: URL, arguments: @Sendable () -> [String], startFailure: String,
                            drive: @escaping @Sendable (JobStart, String?, AgentLineProcess, URL, Record, JobDoorOut, JobDoorRun) async -> Void
    ) async throws -> AsyncThrowingStream<JobEvent, Error> {
        let name = job.contact.name
        let record = try Record.read(job, dataRoot: dataRoot)
        let (host, row) = try recipe(job.contact)
        let approved = try Self.approved(job.contact, row: row, dataRoot: dataRoot)
        let environment: [String: String]
        do { environment = try row.installation.launchEnvironment() }
        catch { throw JobRefusal("\(name)'s installation could not be read: \(error.localizedDescription). Nothing ran.") }
        let folder = try await Self.folder(job.folder, contact: job.contact, host: host, dataRoot: dataRoot)
        let process: AgentLineProcess
        do {
            process = try await AgentLineProcess(executable: approved.path, arguments: arguments(), directory: folder,
                                                 environment: environment, approved: approved)
        } catch let failure as AgentLineProcess.Failure {
            throw failure
        } catch AgentACPClient.Failure.executableChanged {
            throw JobRefusal("\(name)'s program changed or is missing since it was approved. Reconnect it (agent.connect) to approve it. Nothing ran.")
        } catch { throw JobRefusal("\(name)\(startFailure): \(error.localizedDescription). Nothing ran.") }
        let (stream, continuation) = AsyncThrowingStream<JobEvent, Error>.makeStream()
        let out = JobDoorOut(continuation, contact: job.contact, process: process)
        let run = JobDoorRun()
        run.drive { await drive(job, resuming, process, folder, record, out, run) }
        continuation.onTermination = { _ in run.cancel() }
        return stream
    }

    static func stopCancelledProcess(_ process: AgentLineProcess, job: JobStart, dataRoot: URL, live: JobDoorLive,
                                     key: String?, run: JobDoorRun, out: JobDoorOut, pump: Task<Void, Never>? = nil) async {
        let unconfirmed = await closeProcess(process, pump: pump)
        if let unconfirmed {
            RepairOwed.owe(dataRoot, id: job.job + ":stop", kind: .message, operation: "agent.job:" + job.job + ":stop",
                owner: job.contact.name, words: "Job \(job.job)'s process termination is unconfirmed: \(unconfirmed)",
                lever: "Inspect the retained process before starting more work through this contact.")
        }
        if let key { await live.release(key, run) }
        out.stopped("the job was stopped")
    }

    private static func closeProcess(_ process: AgentLineProcess, pump: Task<Void, Never>?) async -> String? {
        let unconfirmed = await process.stop()
        pump?.cancel()
        await pump?.value
        return unconfirmed
    }

    static func finishProcess(_ process: AgentLineProcess, job: JobStart, since: Date, outcome: JobOutcome, report: String?, model: String?,
                              live: JobDoorLive, key: String?, run: JobDoorRun, out: JobDoorOut,
                              pump: Task<Void, Never>? = nil, terminalSession: String? = nil) async {
        let unconfirmed = await closeProcess(process, pump: pump)
        if let key { await live.release(key, run) }
        var failures = [out.permissionFailureMessage, unconfirmed.map { "Program termination is unconfirmed: " + $0 }].compactMap { $0 }
        if !failures.isEmpty, case .failed(let cause) = outcome, !failures.contains(cause) { failures.insert(cause, at: 0) }
        var ending = failures.isEmpty ? outcome : .failed(failures.joined(separator: " "))
        if ending == .finished {
            do {
                let made = try await JobDoorArtifacts.deliverable(job, since: since, report: report, model: model)
                out.send(.deliverable(made))
                if let failure = made.inventoryFailure { ending = .failed(failure) }
            } catch {
                out.send(.deliverable(JobDeliverable(artifacts: [], report: report, model: model)))
                ending = .failed("Its deliverable could not be inventoried: \(error.localizedDescription)")
            }
        }
        out.send(.ended(ending, session: terminalSession))
    }

    struct Record: Sendable {
        let startedAt: Date
        let commission: AgentJob.Commission
        let codexThread: String?

        static func read(_ job: JobStart, dataRoot: URL) throws -> Record {
            do {
                let kept = try AgentJobStore(dataRoot: dataRoot).job(job.job)
                return Record(startedAt: kept.startedAt, commission: kept.commission, codexThread: kept.codexThread)
            } catch { throw JobRefusal("Job \(job.job) could not be read before its door opened: \(error.localizedDescription). Nothing ran.") }
        }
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

    static func resumed(_ brief: String) -> String {
        """
        The app that gave you this job restarted before you finished, so this run ended early. Pick the job up where you left off in this same \
        session and finish it. The job, as it was given:

        \(brief)
        """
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
            if !turn[AgentWorld.IndependentCatalog.self], !PeerTrust.ownerTrusts(agent, dataRoot: root) {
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
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
