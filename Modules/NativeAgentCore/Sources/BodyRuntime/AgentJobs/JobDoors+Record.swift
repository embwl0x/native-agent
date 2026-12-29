import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `JobDoors+Record.swift` | Read a sent attempt from the program's record after either process leaves, without opening a new turn. |

extension JobDoors {
    static func recorded(_ job: JobStart) -> JobRun {
        open(job, run: JobDoorRun {}) { out, _ in
            await finishRecord(job, out: out)
        }
    }

    static func finishRecord(_ job: JobStart, out: JobDoorOut, close: @Sendable () async -> Void = {}) async {
        do {
            let saved = try job.attempt.store.job(job.job)
            let root = job.attempt.dataRoot
            let expected = job.attempt.earlier.flatMap { $0.interrupted ? nil : $0.id } ?? job.attempt.id
            guard let attempt = saved.attempt, attempt.id == expected, attempt.sent != nil, !saved.state.isTerminal, attempt.stop == nil,
                  let session = saved.session, try DataRootLife.isCurrent(saved.lifeID, in: root) else { throw LostSight(why: .unmatched) }
            let result: AgentJobs.SendEnding
            switch flags(job.contact) {
            case .codex:
                result = try await CodexSessions.reading(saved, thread: session, client: attempt.id, watching: true, root: root)
            case .claude:
                let sources = ClaudeSessions.Sources(home: InstallPaths.current.home, root: root, turn: Turn(root: root, session: job.commission.session))
                result = try await sources.follow(attempt, session: session, job: job.job)
            default:
                guard ACPJobDoor.isGrok(job.contact) else { throw LostSight(why: .unreadable) }
                result = try await ACPJobDoor.follow(job, attempt: attempt, session: session)
            }
            await close()
            if result.outcome == .finished {
                out.send(.ended(await deliver(job, report: result.answer, model: result.model, out: out)))
            } else {
                if let partial = JobDeliverable.partial(result.answer, model: result.model) { out.send(.deliverable(partial)) }
                out.send(.ended(result.outcome))
            }
        } catch {
            await close()
            out.send(.ended(.unknown("The saved session did not confirm its result.", lost: (error as? LostSight)?.why ?? .unreadable)))
        }
    }
}

extension ClaudeSessions.Sources {
    func follow(_ attempt: AgentJob.Attempt, session: String, job: String) async throws -> AgentJobs.SendEnding {
        guard SessionStory.identifier(.string(session)) == session else { throw LostSight(why: .unmatched) }
        let watch = try AgentJobs.RecordWatch([transcript(session)])
        defer { watch.cancel() }
        var events = watch.events.makeAsyncIterator()
        repeat {
            try Task.checkCancellation()
            do {
                switch try await earlier(attempt, session: session, job: job) {
                case .finished(let text, let model):
                    var ending = AgentJobs.SendEnding(.finished, answer: text)
                    ending.model = model
                    return ending
                case .interrupted: return .init(.stopped("Its turn was interrupted."))
                case .open(_, let why):
                    let current = try AgentJobStore(dataRoot: root).job(job)
                    if current.attempt?.background?.outstanding != true || why != .unreadable {
                        try await AgentJobs.gap(job, root: root, why: why)
                    }
                }
            } catch {
                try Task.checkCancellation()
                try await AgentJobs.gap(job, root: root, why: (error as? LostSight)?.why ?? .unreadable)
            }
        } while await events.next() != nil
        throw LostSight(why: .gone)
    }
}
