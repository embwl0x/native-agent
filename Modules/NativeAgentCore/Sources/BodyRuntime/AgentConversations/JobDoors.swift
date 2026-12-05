import MacNerves
import Foundation
import NativeAgentCore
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
        let approved = try Self.approved(job.contact)
        let (host, row) = try recipe(job.contact)
        let environment: [String: String]
        do { environment = try row.installation.launchEnvironment() }
        catch { throw JobRefusal("\(name)'s installation could not be read: \(error.localizedDescription). Nothing ran.") }
        let folder = try await Self.folder(job, host: host, dataRoot: dataRoot)
        let process: AgentLineProcess
        do {
            process = try AgentLineProcess(executable: approved.path, arguments: arguments(), directory: folder,
                                           environment: environment, approved: approved)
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
        let failures = [out.permissionFailureMessage, unconfirmed.map { "Program termination is unconfirmed: " + $0 }].compactMap { $0 }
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

        static func read(_ job: JobStart, dataRoot: URL) throws -> Record {
            do {
                let kept = try AgentJobStore(dataRoot: dataRoot).job(job.job)
                return Record(startedAt: kept.startedAt, commission: kept.commission)
            } catch { throw JobRefusal("Job \(job.job) could not be read before its door opened: \(error.localizedDescription). Nothing ran.") }
        }
    }

    /// A command-line organ works in the job's folder; a job with no place works in its contact's own folder, where it may not write.
    static func folder(_ job: JobStart, host: String, dataRoot: URL) async throws -> URL {
        let own = job.folder ?? job.contact.hostWorkspace.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? AgentHostConnection.builderWorkspaceRoot(dataRoot: dataRoot).appendingPathComponent("agent-bridge-runs/" + host, isDirectory: true)
        if job.folder == nil {
            do { try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
            catch { throw JobRefusal("\(job.contact.name)'s own folder \(own.path) could not be made: \(error.localizedDescription). Nothing ran.") }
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

    /// The approved program bound to this contact at connection, or why there is none.
    static func approved(_ contact: AgentPeerContact) throws -> AgentACPExecutable {
        guard let approved = contact.approvedACPExecutable else {
            throw JobRefusal("\(contact.name) has no approved program bound to it. Reconnect it (agent.connect) to approve its program. Nothing ran.")
        }
        return approved
    }
}

struct JobDoorFailure: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
