import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `AgentJobs+Look.swift` | Read again how one exact attempt ended in the session it ran in, never sending: an ending now certain replaces the unknown one, and the files an unfinished job left are listed without touching them |

extension AgentJobs {
    private enum Seen: Sendable {
        case ending(SendEnding)
        case result(called: String?, take: @Sendable (JobStart) -> JobRun)
        case open(String)

        var called: String? {
            switch self {
            case .ending(let ending): ending.called
            case .result(let called, _): called
            case .open: nil
            }
        }
    }

    static func acts(_ job: AgentJob, dataRoot: URL) -> [AgentJob.Act] {
        job.acts.filter { $0.kind != .look || job.send != nil || look(job, dataRoot: dataRoot) != nil }
    }

    static func observe(_ job: AgentJob, watching: Bool, dataRoot: URL) async throws -> SendEnding {
        guard let access = job.fileAccess, access.invalidMode == nil, !access.noPathfulReads else { throw LostSight(why: .unreadable) }
        switch job.send {
        case .claude(let session, let boundary)?:
            guard let boundary, boundary.inbox.id == session else { throw LostSight(why: .unmatched) }
            return try await ClaudeSessions.reading(job, boundary: boundary, watching: watching, root: dataRoot)
        case .codex(let thread)?:
            guard let client = job.attempt?.id else { throw LostSight(why: .unmatched) }
            return try await CodexSessions.reading(job, thread: thread, client: client, watching: watching, root: dataRoot)
        case nil: throw LostSight(why: .unmatched)
        }
    }

    static func lookAgain(_ job: AgentJob, turn: Turn, dataRoot: URL) async throws -> (job: AgentJob, found: String) {
        let store = AgentJobStore(dataRoot: dataRoot), register = AppToolExecutor.jobRegistrar(dataRoot: dataRoot)
        let peer = try AgentPeerStore(dataRoot: dataRoot).list().first { $0.id == job.contact }
        let seen: Seen
        do {
            if job.send != nil {
                let ending = try await observe(job, watching: false, dataRoot: dataRoot)
                if case .unknown(_, let lost) = ending.outcome { seen = .open((lost ?? .unreadable).words) } else { seen = .ending(ending) }
            } else { seen = try await managed(job, peer: peer, dataRoot: dataRoot) }
        } catch is CancellationError { throw CancellationError() }
        catch { seen = .open(error.localizedDescription) }
        if case .open(let why) = seen { return (try store.job(job.id), "Read again just now, and its ending is still unknown: \(why)") }
        let told = turn.personAct == nil && job.done?.command == nil && turn.verifiedSessionID != nil && turn.verifiedSessionID == job.commission.session
        let opening = try await retake(job, attempt: nil, dataRoot: dataRoot, when: { $0.canLookAgain }, clearing: {
            if let turn = seen.called { $0.sawCodexTurn(turn, thread: $0.session) }
        }) { opened in
            switch seen {
            case .ending(let ending): await endSend(opened.id, root: dataRoot, ending, told: told)
            case .result(_, let take):
                do {
                    guard let peer else { throw LostSight(why: .gone) }
                    let run = try await take(Self.start(opened, peer: peer, dataRoot: dataRoot))
                    await AgentJobFlights.shared.steer(opened.id, dataRoot: dataRoot, run.halt)
                    await consume(opened.id, run.events, told: told, dataRoot: dataRoot, register: register)
                } catch {
                    await settle(opened.id, .unknown(error.localizedDescription, lost: (error as? LostSight)?.why ?? .unreadable),
                                 store: store, dataRoot: dataRoot, register: register)
                }
            case .open: return
            }
        }
        guard case .flew = opening else { return (try store.job(job.id), "This job changed while it was being read. This is how it stands now.") }
        if job.done?.command == nil { await AgentJobFlights.shared.landing(job.id, dataRoot: dataRoot) }
        turn.openedJob(job.id)
        let now = try store.job(job.id)
        now.observed(by: turn)
        if now.ending != nil { return (now, "Read again just now, and that turn's ending is certain. It replaced the unknown one.") }
        return (now, now.state.isTerminal ? "Read again just now. That turn had ended, but what it gave could not be taken in, so its ending still counts as unknown."
            : "Read again just now. That turn had ended, and what it gave is being taken in now; its ending comes back to you.")
    }

    private static func managed(_ job: AgentJob, peer: AgentPeerContact?, dataRoot: URL) async throws -> Seen {
        guard let peer, let attempt = job.attempt, let session = job.session ?? attempt.called else { throw LostSight(why: .unmatched) }
        if A2AJobDoor().serves(peer) {
            let task = attempt.called ?? session
            let (result, link) = try await A2AJobDoor.read(task, contact: peer)
            return result.terminal ? .result(called: nil, take: { A2AJobDoor.follow($0, task: task, first: result, link: link) })
                : .open("its task is \(result.state)")
        }
        switch JobDoors.flags(peer) {
        case .claude:
            let sources = ClaudeSessions.Sources(home: InstallPaths.current.home, root: dataRoot, turn: Turn(root: dataRoot, session: job.commission.session))
            switch try await sources.earlier(attempt, session: session) {
            case .finished(let text, let model): return .result(called: nil, take: { JobDoors.imported($0, report: text, model: model) })
            case .interrupted: return .ending(SendEnding(.stopped("its turn was interrupted")))
            case .open(let why, _): return .open(why)
            }
        case .codex:
            switch try await CodexSessions.again(job, thread: session, attempt: attempt, root: dataRoot) {
            case .ended(let found):
                return switch found.outcome {
                case .finished: .result(called: found.called, take: { JobDoors.imported($0, report: found.answer, model: nil) })
                case .unknown(let why, _): .open(why)
                default: .ending(found)
                }
            case .running: return .open("its Codex turn is still running")
            }
        default: throw LostSight(why: .unreadable)
        }
    }

    static func left(by job: AgentJob) async -> AgentJob.Left? {
        guard !job.isOwn, job.send == nil, job.attempt?.sent != nil, job.envelope.writes, let folder = job.envelope.folder else { return nil }
        func kept(_ files: [String], _ gap: String?) -> AgentJob.Left {
            .init(files: Array(files.prefix(200)), count: files.count, gap: gap, at: Date())
        }
        if let worktree = job.worktree {
            switch await changes(in: worktree) {
            case .success(let files): return kept(files, nil)
            case .failure(let failure): return kept([], failure.message)
            }
        }
        do {
            let found = try await JobDoorArtifacts.changed(in: URL(fileURLWithPath: folder, isDirectory: true), since: job.startedAt)
            return kept(found.files.map { NativeAgentWorkspaceRoot.relativePath($0.path, under: folder) ?? $0.path }, found.gap)
        } catch { return kept([], error.localizedDescription) }
    }
}
