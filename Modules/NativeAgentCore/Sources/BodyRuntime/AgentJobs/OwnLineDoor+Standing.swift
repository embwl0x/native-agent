import Foundation
import DeskCore
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `OwnLineDoor+Standing.swift` | Where a commissioned line stands, read from its own transcript by following each card to the turn that continued it, who it runs as and under which saved assignment, and the answer that settles the same commission |

extension AgentJob {
    struct Ran: Codable, Sendable, Equatable {
        enum Notebook: String, Codable, Sendable { case writable = "read and write", readOnly = "read only", none }

        let name: String
        let assignment: Int?
        var model: String?
        let notebook: Notebook
        let savedWords: Bool
    }
}

extension OwnLineDoor {
    enum Place: Sendable {
        case answered(ChatResponse, sources: [String])
        case waiting(JobPermissionRequest, said: String?)
    }

    struct Worn: Sendable {
        let instructions: String?
        let helper: BotDefinition?
        let answer: String?
        let ran: AgentJob.Ran?

        func on(_ turn: Turn, job: AgentJob) -> Turn {
            turn.with(\.lineInstructions, instructions).with(\.lineHelper, helper).with(\.lineAnswer, answer)
                .with(\.providerChoice, turn.providerChoice ?? job.choice).with(\.lineBirth, job.from.map { (line: job.id, from: $0) })
        }
    }

    static func current(_ saved: AgentJob.Helper, dataRoot: URL) throws -> BotDefinition? {
        do {
            let bot = try BotDefinitionStore(dataRoot: dataRoot).get(saved.id)
            return bot.deleted == true ? nil : bot
        } catch StandingBotsError.notFound { return nil }
    }

    static func worn(_ job: AgentJob, steered: Bool, dataRoot: URL) throws -> Worn {
        let answer: String? = try job.result.map { schema in
            try "End your answer with one JSON value of this schema, nothing after it: " + schema.serialize(pretty: false)
        }
        guard let saved = job.helper else { return Worn(instructions: job.instructions, helper: nil, answer: answer, ran: nil) }
        guard let bot = try current(saved, dataRoot: dataRoot) else {
            return Worn(instructions: job.instructions.map(BotChatContract.withoutNotebook), helper: nil, answer: answer,
                        ran: .init(name: saved.name, assignment: saved.version, model: job.choice?.model, notebook: .none, savedWords: true))
        }
        return Worn(instructions: try BotChatContract.standingInstructions(for: bot, canLearn: !steered), helper: bot, answer: answer,
                    ran: .init(name: bot.name, assignment: bot.briefVersion, model: job.choice?.model, notebook: steered ? .readOnly : .writable, savedWords: false))
    }

    static func dressed(_ turn: Turn, session: String, dataRoot: URL) throws -> Turn {
        guard AgentJob.isID(session), InlineInteraction.Continuation.continues(turn.run),
              let job = try AgentJobStore(dataRoot: dataRoot).jobs().first(where: { $0.id == session }), job.isOwn else { return turn }
        guard job.attempt?.stop == nil || !(job.state == .stopped || job.state == .needsYou) else {
            throw ToolFailureError("This piece of work was stopped, so nothing of it was run. The answer is saved on its card.", effects: .none)
        }
        let steered = turn.untrustedSteering || !PeerTrust.ownerTrustsAll((job.peers ?? []) + (job.elevated ?? []), dataRoot: dataRoot)
        return try worn(job, steered: steered, dataRoot: dataRoot).on(turn, job: job)
    }

    static func place(_ job: AgentJob, attempt: AgentJob.Attempt, dataRoot: URL) async throws -> Place? {
        let path = dataRoot.appendingPathComponent("chat/messages/\(job.id).jsonl")
        let rows = try await DurableFiles.withFileLock(path) { try await StandingTranscripts.saved(at: path) }.rows
        let cards = InlineInteractionCoordinator.interactionsByRow(in: try rows.filter(\.isCard).map { .object(try $0.opened()) }).map(\.interaction)
        func latest(_ card: InlineInteraction) -> InlineInteraction {
            var card = card, seen = Set([card.id])
            while let next = card.replacedBy, seen.insert(next).inserted, let taken = cards.last(where: { $0.id == next }) { card = taken }
            return card
        }
        let last = attempt.digest == nil ? rows.last { ["user", "assistant"].contains($0.role) } : nil
        let named = attempt.digest == nil && last?.role == "assistant" ? last?.savedRunID.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } : nil
        if attempt.digest == nil, last?.role != "assistant" { return nil }
        var run = named ?? attempt.id, found: Place?, runs = Set<String>()
        while runs.insert(run).inserted {
            guard let row = rows.last(where: { $0.role == "assistant" && $0.savedRunID == run }), let at = row.recordedDate, at >= job.startedAt,
                  let response = try await TurnRunner.savedTranscriptReply(dataRoot: dataRoot, sessionId: job.id, runId: run),
                  response.terminalState != .interrupted else { return found }
            guard response.terminalState == .waiting else {
                let steering = row.facts["untrusted_sources"]?.arrayValue?.compactMap(\.stringValue) ?? ["unrecorded"]
                return .answered(response, sources: Array(Set(steering + (job.peers ?? []))).sorted())
            }
            let card = (cards.last { $0.continuation?.originRunId == run } ?? cards.last { $0.id == job.request?.card }).map(latest)
            let said = ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters)
            found = .waiting(asking(card, detail: response.statusDetail, conversation: job.id), said: said)
            guard let next = card?.continuation?.resumeRunId else { return found }
            run = next
        }
        return found
    }

    private static func asking(_ card: InlineInteraction?, detail: String?, conversation: String) -> JobPermissionRequest {
        guard let card else {
            return JobPermissionRequest(id: "line:" + conversation, title: detail ?? "Your line is waiting for the user.", asks: .user,
                how: "The user answers it in the line's own conversation \(conversation).", theirs: [])
        }
        return JobPermissionRequest(id: "card:" + card.id, title: card.title, subject: card.why.isEmpty ? nil : card.why, asks: .user,
            how: "The user answers it on its card in the line's own conversation \(conversation). That answer continues this same work.",
            card: card.id, resumes: card.continuation?.resumeRunId, theirs: [])
    }

    static func standing(_ job: AgentJob, dataRoot: URL) async throws -> JobRun? {
        guard let attempt = job.attempt, let place = try await place(job, attempt: attempt, dataRoot: dataRoot) else { return nil }
        return settled(place)
    }

    static func settled(_ place: Place) -> JobRun {
        let (stream, continuation) = AsyncThrowingStream<JobEvent, Error>.makeStream()
        settle(place, into: continuation)
        return JobRun(events: stream, halt: { _ in })
    }

    static func settle(_ place: Place, into continuation: AsyncThrowingStream<JobEvent, Error>.Continuation) {
        switch place {
        case .waiting(let request, let said):
            if let partial = JobDeliverable.partial(said, model: nil) { continuation.yield(.deliverable(partial)) }
            continuation.yield(.suspended(request))
        case .answered(let response, let sources):
            let ending = Self.ending(response)
            if case .interrupted = ending {} else {
                let answer = ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.yield(.deliverable(JobDeliverable(artifacts: [], report: answer.isEmpty ? nil : answer, model: response.model,
                                                               sources: sources.isEmpty ? nil : sources, partial: ending != .finished)))
            }
            continuation.yield(.ended(ending))
        }
        continuation.finish()
    }

    static func ending(_ response: ChatResponse) -> JobOutcome {
        let detail = response.statusDetail.map { ": " + $0 } ?? ""
        return switch response.terminalState {
        case .completed?: .finished
        case nil, .waiting?:
            .unknown("Your line's turn returned without a state that ends it; inspect its retained run before continuing.", lost: .unreadable)
        case .failed?: .failed("Your line's turn failed" + detail)
        case .stopped?: .stopped("its turn was stopped" + detail)
        case .interrupted?: .interrupted(restarted)
        }
    }
}

extension AgentJobs {
    static func lineMoved(_ session: String, run: String, to response: ChatResponse?, sources: [String], dataRoot: URL) async {
        guard InlineInteraction.Continuation.continues(run) else { return }
        let store = AgentJobStore(dataRoot: dataRoot)
        await AgentJobFlights.shared.landing(session, dataRoot: dataRoot)
        do {
            guard let job = try store.jobs().first(where: { $0.id == session }), job.isOwn, job.state == .needsYou,
                  job.request?.resumes == run, job.attempt?.ending == nil else { return }
            _ = await begin(job.id, dataRoot: dataRoot, fresh: false, register: AppToolExecutor.jobRegistrar(dataRoot: dataRoot)) {
                guard let response else { throw LostSight(why: .unreadable, detail: "the turn that continued it could not be saved.") }
                if response.terminalState == .waiting, let next = try await OwnLineDoor.standing(job, dataRoot: dataRoot) { return next }
                return OwnLineDoor.settled(.answered(response, sources: Array(Set(sources + (job.peers ?? []))).sorted()))
            }
        } catch { unkept(session, "read the answer to its card", error) }
    }

    static func ran(_ job: AgentJob, dataRoot: URL) -> (as: JobEntry.RanAs?, since: String?) {
        guard let helper = job.helper, job.attempt?.sent != nil else { return (nil, nil) }
        guard let ran = job.attempt?.ran else { return (nil, "The assignment it ran with was not recorded.") }
        let used = JobEntry.RanAs(name: ran.name, assignmentVersion: ran.assignment, model: ran.model, notebook: ran.notebook.rawValue,
            words: ran.savedWords ? "the ones saved with this work, because the helper is gone" : "the helper's own")
        do {
            guard let now = try OwnLineDoor.current(helper, dataRoot: dataRoot) else {
                return (used, ran.savedWords ? nil : "\(ran.name) was deleted after this ran.")
            }
            var since: [String] = []
            if let assignment = ran.assignment, assignment != now.briefVersion {
                since.append("Its assignment changed: this ran version \(assignment), and it is version \(now.briefVersion) now.")
            }
            if now.name != ran.name { since.append("It was called \(ran.name) then and is called \(now.name) now.") }
            if now.modelPinned == true, let model = now.model, let used = ran.model, model != used { since.append("It thought with \(used) then and is set to \(model) now.") }
            return (used, since.isEmpty ? nil : since.joined(separator: " "))
        } catch { return (used, "Whether the helper changed since could not be read: " + error.localizedDescription) }
    }
}
