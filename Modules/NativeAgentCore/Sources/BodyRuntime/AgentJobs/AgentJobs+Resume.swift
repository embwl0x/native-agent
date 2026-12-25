import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentJobs+Resume.swift` | Start an attempt in its own flight, end what runs when the app closes, and at launch bring each owed return and settle, follow or name unknown each open attempt by its own identity. |

extension AgentJobs {
    static func begin(_ id: String, dataRoot: URL, fresh: Bool, register: @escaping AgentJobRegistrar,
                      _ start: @Sendable () async throws -> JobRun) async -> (any Error)? {
        let flights = AgentJobFlights.shared
        guard await flights.board(id, dataRoot: dataRoot) else { return nil }
        do {
            let run = try await start()
            await flights.fly(id, dataRoot: dataRoot, halt: run.halt) { await consume(id, run.events, dataRoot: dataRoot, register: register) }
            return nil
        } catch {
            await NativeAgentCore.settle { await unstarted(id, error, dataRoot: dataRoot, fresh: fresh, register: register) }
            await flights.unboard(id, dataRoot: dataRoot)
            return error
        }
    }

    private static func unstarted(_ id: String, _ error: any Error, dataRoot: URL, fresh: Bool, register: @escaping AgentJobRegistrar) async {
        let store = AgentJobStore(dataRoot: dataRoot)
        let attempt: AgentJob.Attempt?
        do { attempt = try store.job(id).attempt }
        catch { return unkept(id, "be read after it did not start", error) }
        let why = error.localizedDescription, ending: JobOutcome
        if attempt?.sent == nil {
            if fresh, attempt?.stop == nil {
                do { try store.withdraw(id) } catch { unkept(id, "withdraw a refused commission", error) }
                return
            }
            ending = .notSent(why)
        } else if attempt?.interrupted == true {
            ending = .stopped("its earlier turn was cut short and it could not be continued: " + why)
        } else {
            ending = .unknown(fresh ? why + " " + uncertainStart
                : "The app closed before the job ended, and " + why + " How it ended is unknown. Nothing was resent.", lost: (error as? LostSight)?.why)
        }
        await settle(id, ending, store: store, dataRoot: dataRoot, register: register)
    }

    public static func resume(service: AgentJobService, register: @escaping AgentJobRegistrar) async {
        let dataRoot = service.dataRoot, store = service.store
        let jobs: [AgentJob]
        do { jobs = try store.jobs() }
        catch { return unkept("jobs", "be read at launch", error) }
        for job in jobs where job.returnOwed == true && !job.pickupOverdue {
            guard !Task.isCancelled else { return }
            await bring(job, store: store, dataRoot: dataRoot)
        }
        let peers: [AgentPeerContact]?
        do { peers = try AgentPeerStore(dataRoot: dataRoot).list() }
        catch {
            peers = nil
            unkept("jobs", "be read at launch", error)
        }
        for candidate in jobs where !candidate.state.isTerminal {
            guard !Task.isCancelled else { return }
            let current: AgentJob?
            do { current = try store.jobs().first { $0.id == candidate.id } }
            catch { return unkept(candidate.id, "be read at launch", error) }
            guard let job = current, !job.state.isTerminal else { continue }
            await pickUp(job, peers: peers, service: service, register: register)
        }
    }

    private static func pickUp(_ job: AgentJob, peers: [AgentPeerContact]?, service: AgentJobService, register: @escaping AgentJobRegistrar) async {
        let dataRoot = service.dataRoot, store = service.store
        func close(_ ending: JobOutcome) async {
            guard await AgentJobFlights.shared.board(job.id, dataRoot: dataRoot) else { return }
            await AgentJobFlights.shared.fly(job.id, dataRoot: dataRoot, halt: { _ in }) {
                await settle(job.id, ending, store: store, dataRoot: dataRoot, register: register)
            }
        }
        if let ending = job.ending, job.attempt?.interrupted != true { return await close(ending) }
        if job.attempt?.sent == nil, job.attempt?.stop != nil || !job.isOwn {
            return await close(.notSent("the app closed before it went out."))
        }
        if job.isOwn, job.state == .needsYou, job.attempt?.stop != nil, !job.isContinuing {
            return await close(.stopped(job.stopAsker + " asked while it waited for the user's answer"))
        }
        if job.send != nil {
            if job.attempt?.stop != nil { return await close(.unknown(uncertainStart)) }
            await watchSend(job, root: dataRoot, close: {}) {
                try await observe(job, watching: true, dataRoot: dataRoot)
            }
            return
        }
        guard !job.isOwn else {
            let line = service.ownLine
            _ = await begin(job.id, dataRoot: dataRoot, fresh: false, register: register) { try await line.start(job, elevated: []) }
            return
        }
        guard let peers else { return }
        let peer = peers.first { $0.id == job.contact }, runner = peer.map { service.runner(for: $0) }
        _ = await begin(job.id, dataRoot: dataRoot, fresh: false, register: register) {
            guard let peer, let runner else { throw JobRefusal("its contact is no longer in your contacts.") }
            guard job.session != nil || job.attempt?.called != nil else { throw JobRefusal("it had no session to look it up in.") }
            return try await runner.start(Self.start(job, peer: peer, dataRoot: dataRoot))
        }
    }

    static func leave(service: AgentJobService) async {
        await BodyCommands.shared.leave(service.dataRoot)
        await AgentJobFlights.shared.leave(service.dataRoot)
    }
}
