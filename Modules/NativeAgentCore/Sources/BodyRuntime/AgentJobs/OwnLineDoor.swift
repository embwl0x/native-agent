import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `OwnLineDoor.swift` | `OwnLineDoor`: agent.job self runs a turn of the agent's in its own work conversation, admitted like any turn; an ended line continues there with the words it was last given, which a restart mid-turn carries; a restart leaves the line open |

public struct OwnLineDoor: Sendable {
    private static let surface = "chat"
    private static let restarted = "The app quit during your line's turn; the line stays open and picks up when the app opens again."
    let dataRoot: URL
    let engine: NativeAgentEngine.Reference

    func start(_ job: AgentJob, elevated: [String]) async throws -> AsyncThrowingStream<JobEvent, Error> {
        let first = job.brief.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) } ?? job.id
        do { try await SessionConversation.declare(job.id, kind: .builder, title: (job.helper?.name ?? "Line") + ": " + first,
            source: ChatThreadKind.transcriptSource(surface: Self.surface), dataRoot: dataRoot) }
        catch { throw JobRefusal("Your line's conversation could not be opened: \(error.localizedDescription). Nothing was started.") }
        return run(job, message: job.brief, elevated: elevated)
    }

    func next(_ job: AgentJob, elevated: [String]) -> AsyncThrowingStream<JobEvent, Error> {
        run(job, message: job.said ?? job.brief, elevated: elevated)
    }

    public func resume(_ job: AgentJob) async throws -> AsyncThrowingStream<JobEvent, Error> {
        run(job, message: """
            The app restarted before you finished this line, so its turn ended early. Pick it up where you left off in this conversation and finish it. \
            The work, as you last gave it:

            \(job.said ?? job.brief)
            """, elevated: [])
    }

    private func run(_ job: AgentJob, message: String, elevated: [String]) -> AsyncThrowingStream<JobEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.started(session: job.id))
                do {
                    if case let (response, sources)? = try await turn(job, message: message, elevated: elevated, progress: { event in
                        if let note = Self.progressNote(event) { continuation.yield(.working(note: note)) }
                    }) {
                        let ending = Self.ending(response, conversation: job.id)
                        if case .ended = ending {
                            let answer = ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            continuation.yield(.deliverable(JobDeliverable(artifacts: [], report: answer.isEmpty ? nil : answer, model: response.model, sources: sources.isEmpty ? nil : sources)))
                        }
                        continuation.yield(ending)
                    } else {
                        continuation.yield(.interrupted(Self.restarted))
                    }
                } catch is CancellationError {
                } catch {
                    continuation.yield(.ended(.failed("Your line's turn failed: \(error.localizedDescription)")))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func turn(_ job: AgentJob, message: String, elevated: [String], progress: @escaping TurnEventSink) async throws -> (ChatResponse, [String])? {
        let session = job.id
        var origin = ChatMessageOrigin(surface: Self.surface, agent: "self", authored: .agent)
        origin.peerSources = Array(Set((job.peers ?? []) + (job.elevated ?? []))).sorted()
        origin.elevatedPeerSources = elevated.isEmpty ? nil : elevated
        let request = TurnRequest(message: message, sessionID: session, fileAccess: job.fileAccess?.mode ?? "auto", surface: Self.surface,
            envelope: TurnEnvelope(surface: Self.surface, agent: "self", declaredRemote: false),
            verifiedSessionID: session, origin: origin, threadKind: .builder)
        let helper: BotDefinition? = try job.helper.flatMap { saved in
            let bot = try BotDefinitionStore(dataRoot: dataRoot).get(saved.id)
            return bot.deleted == true ? nil : bot
        }
        let answer: String? = try job.result.map { schema in
            try "End your answer with one JSON value of this schema, nothing after it: " + String(decoding: schema.serializedData(pretty: false), as: UTF8.self)
        }
        let ingress = try request.turn(dataRoot: dataRoot).with(\.fileAccessCeiling, job.fileAccess ?? .init())
            .with(\.lineInstructions, helper.map { try BotChatContract.standingInstructions(for: $0) } ?? job.instructions)
            .with(\.lineHelper, helper).with(\.lineAnswer, answer)
            .with(\.providerChoice, job.choice).with(\.lineBirth, job.from.map { (line: job.id, from: $0) })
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

    static func ending(_ response: ChatResponse, conversation: String) -> JobEvent {
        let detail = response.statusDetail.map { ": " + $0 } ?? ""
        switch response.terminalState {
        case .completed?: return .ended(.finished)
        case nil: return .ended(.failed("Your line's turn returned without a terminal state; inspect its retained run before continuing."))
        case .failed?: return .ended(.failed("Your line's turn failed" + detail))
        case .stopped?: return .ended(.stopped("its turn was stopped" + detail))
        case .interrupted?: return .interrupted(restarted)
        case .waiting?:
            let card = response.pendingApprovalID.map { " (card \($0))" } ?? ""
            return .ended(.stopped("its turn is waiting on you\(card)\(detail); answering it continues the line in its own conversation \(conversation)"))
        }
    }
}
