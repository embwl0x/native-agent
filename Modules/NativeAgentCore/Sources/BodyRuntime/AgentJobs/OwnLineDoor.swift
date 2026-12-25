import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `OwnLineDoor.swift` | Run a commissioned line's attempt as the turn that carries its id, with the current helper assignment, notebook access and saved model choice, and read an earlier attempt's own reply before giving it another |

public struct OwnLineDoor: Sendable {
    private static let surface = "chat"
    static let restarted = "The app quit during your line's turn; the line stays open and picks up when the app opens again."
    let dataRoot: URL
    let engine: NativeAgentEngine.Reference

    func start(_ job: AgentJob, elevated: [String]) async throws -> JobRun {
        let attempt = JobAttempt(job, dataRoot: dataRoot)
        guard let earlier = attempt.earlier else {
            if job.continued == nil { try await declare(job) }
            return run(job, attempt, elevated: elevated)
        }
        if !earlier.interrupted, let stands = try await Self.standing(job, dataRoot: dataRoot) { return stands }
        guard job.request?.card == nil else { throw LostSight(why: .unreadable, detail: "the turn that waits on its card could not be read.") }
        return run(job, attempt, elevated: [])
    }

    private func declare(_ job: AgentJob) async throws {
        let first = job.brief.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) } ?? job.id
        do { try await SessionConversation.declare(job.id, kind: .builder, title: (job.helper?.name ?? "Line") + ": " + first,
            source: ChatThreadKind.transcriptSource(surface: Self.surface), dataRoot: dataRoot) }
        catch { throw JobRefusal("Your line's conversation could not be opened: \(error.localizedDescription). Nothing was started.") }
    }

    private func run(_ job: AgentJob, _ attempt: JobAttempt, elevated: [String]) -> JobRun {
        let (stream, continuation) = AsyncThrowingStream<JobEvent, Error>.makeStream()
        let task = Task {
            let outcome: JobOutcome
            do {
                let worn = try Self.worn(job, steered: !PeerTrust.ownerTrustsAll((job.peers ?? []) + (job.elevated ?? []) + elevated, dataRoot: dataRoot), dataRoot: dataRoot)
                let turnID = Turn.mintID()
                try attempt.claim(after: attempt.earlier?.id ?? "start", session: job.id, interrupted: attempt.earlier != nil, ran: worn.ran, turn: turnID)
                do {
                    if case let (response, sources)? = try await turn(job, attempt, id: turnID, wearing: worn, elevated: elevated, progress: { event in
                        if let note = Self.progressNote(event) { continuation.yield(.working(note: note)) }
                    }) {
                        guard response.terminalState == .waiting else { return Self.settle(.answered(response, sources: sources), into: continuation) }
                        let held = try attempt.store.job(job.id)
                        guard let saved = held.attempt, let place = try await Self.place(held, attempt: saved, dataRoot: dataRoot) else {
                            throw LostSight(why: .unreadable, detail: "it waits for the user, and its card could not be read")
                        }
                        return Self.settle(place, into: continuation)
                    }
                    outcome = .interrupted(Self.restarted)
                } catch let lost as LostSight {
                    outcome = .unknown(lost.localizedDescription, lost: lost.why)
                } catch is CancellationError {
                    outcome = Task.isCancelled ? .interrupted("Its turn was cancelled.")
                        : ChatCancelFlag.isRestarting ? .interrupted(Self.restarted) : .stopped("its turn was cancelled")
                } catch { outcome = .failed("Your line's turn failed: \(error.localizedDescription)") }
            } catch { outcome = .notSent(error.localizedDescription) }
            continuation.yield(.ended(outcome))
            continuation.finish()
        }
        continuation.onTermination = { if case .cancelled = $0 { task.cancel() } }
        return JobRun(events: stream, halt: { if $0 == .stop { task.cancel() } })
    }

    private func turn(_ job: AgentJob, _ attempt: JobAttempt, id: String, wearing worn: Worn, elevated: [String], progress: @escaping TurnEventSink) async throws -> (ChatResponse, [String])? {
        let session = job.id
        var origin = ChatMessageOrigin(surface: Self.surface, agent: "self", authored: .agent)
        let sources = Array(Set((job.peers ?? []) + (job.elevated ?? []))).sorted()
        origin.peerSources = sources
        origin.elevatedPeerSources = elevated.isEmpty ? nil : elevated
        let request = TurnRequest(message: attempt.words, sessionID: session, fileAccess: job.fileAccess?.mode ?? "auto", surface: Self.surface,
            envelope: TurnEnvelope(surface: Self.surface, agent: "self", declaredRemote: false),
            verifiedSessionID: session, origin: origin, pinnedRunID: .some(attempt.id), threadKind: .builder)
        let ingress = worn.on(request.turn(dataRoot: dataRoot, id: id).with(\.fileAccessCeiling, job.fileAccess ?? .init()), job: job)
        return try await TurnAdmission.admittedAlone(turn: ingress, dataRoot: dataRoot, sessionID: session) { (admitted) -> (ChatResponse, [String])? in
            do {
                let response = try await request.chat(on: engine.resolve().lineChatClient(), holding: admitted, progress: progress)
                return (response, admitted.peerSteering?.checkpointSources ?? [])
            } catch is CancellationError where ChatCancelFlag.interruptedForRestart(ChatCancelFlag.stop(on: admitted)) {
                return nil
            }
        }
    }

    static func progressNote(_ event: TurnStreamEvent) -> String? {
        guard case .toolUse(_, let name, let input) = event else { return nil }
        return "Running " + TurnTraceRedactor.redactText(ToolNameAliases.shown(name, input: input).name)
    }
}
