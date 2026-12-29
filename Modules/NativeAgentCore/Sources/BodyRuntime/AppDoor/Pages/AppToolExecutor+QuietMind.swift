import MindCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
import PersistenceCore
// Blueprint: | `AppToolExecutor+QuietMind.swift` | Owner previews precede bootstrap and effect callbacks |

public typealias QuietMindOutcome = (ok: Bool, detail: String, fields: [String: JSONValue])

extension AppToolExecutor {
    private static let quietMindRetry = " Read \(AppToolExecutor.doorDoctor) to see what is wrong, then try again."

    @MainActor
    public static func quietMindMisses(dataRoot: URL, turn: Turn) async -> QuietMindOutcome {
        let weeks = [MemoryRecoveryReadout.isoWeek(), MemoryRecoveryReadout.isoWeek(ago: 1)]
        let envelope = TurnEnvelope.current(turn: turn, surface: turn.runtime?.surface ?? "chat")
        do {
            let lessons = try await MemoryRecoveryReadout.misses(
                dataRoot: dataRoot, weeks: weeks,
                surface: envelope.agent == nil ? envelope.replyRoute.surface : "bridge")
            return try MissesAnswer(detail: lessons.isEmpty ? "No corrections this week or last."
                        : "Your misses by lesson, this week (\(weeks[0])) / last (\(weeks[1])): "
                            + lessons.map { "\($0.lesson) \($0.count(week: weeks[0]))/\($0.count(week: weeks[1]))" }
                                .joined(separator: ", ") + ".",
                    lessons: lessons).outcome()
        } catch {
            return (false, "The miss ledger could not be read: \(error.localizedDescription)." + Self.quietMindRetry, [:])
        }
    }

    @MainActor
    public static func runQuietMind(
        verb: String, input: [String: JSONValue], runtime: NativeCognitionRuntime,
        dataRoot: URL, remPolicy: TrustPolicy?, turn: Turn,
        dreamEnabled: () async throws -> Bool,
        runDream: () async -> (succeeded: Bool, status: String, error: String?, busy: [String], stopped: Bool),
        previewDream: () async -> QuietMindOutcome,
        runREM: () async -> (succeeded: Bool, message: String)
    ) async throws -> QuietMindOutcome {
        if input["preview"] == .bool(true) {
            if verb == "dream" { return await previewDream() }
            if let clock = MindClockVerb(rawValue: verb) {
                let result = await runtime.runClockNow(verb: clock, input: input, parent: turn)
                return (result.ok, result.why, result.json)
            }
        }
        switch verb {
        case "dream":
            do {
                guard try await dreamEnabled() else {
                    return (false, "I need An inner life and Dreams at night on.", [:])
                }
            } catch {
                return (false, error.localizedDescription,
                    ["status": .string("unavailable"), "error": .string("trust_policy_unavailable")])
            }
            let run = await runDream()
            if run.stopped { return (false, run.status, ["status": .string("stopped")]) }
            guard run.succeeded else {
                return (false, (run.error ?? "The dream pass failed.") + Self.quietMindRetry, [:])
            }
            if !run.busy.isEmpty {
                return (false, run.status + ". Busy, nothing broken: " + run.busy.joined(separator: "; ")
                    + ". Run mind.dream again once that slot opens to settle it.", ["status": .string("busy"), "busy": .array(run.busy.map(JSONValue.string))])
            }
            return try HostWords(run.status + ". app mind.dream_diary shows the entry; a dream written is thought on in your own stream, as a night's is.").outcome()
        case "rem":
            guard let remPolicy else {
                return (false, "The Trust policy that gates REM hasn't been read yet. Try again in a moment.", [:])
            }
            guard DreamREMGatePolicy.innerLifeEnabled, remPolicy.trainingPolicy?.rem_cycle_enabled == true else {
                return (false, """
                    I need An inner life and Weekly dream consolidation on.
                    """, [:])
            }
            let feedback = await runREM()
            guard feedback.succeeded else { return (false, feedback.message + Self.quietMindRetry, [:]) }
            return try HostWords(feedback.message + " Its proposals wait in Approvals.").outcome()
        case "body":
            return try await quietMindBody()
        default: break
        }
        await runtime.bootstrap()
        if let clock = MindClockVerb(rawValue: verb) {
            return try await runtime.runClockNow(verb: clock, input: input, parent: turn).outcome(of: clock)
        }
        let config = await runtime.substrate.configurationSnapshot()
        guard config.enabled else {
            return (false, "Your inner life is off. setting.set with setting settings.inner_life, value true turns it on.", [:])
        }
        func background(_ outcome: LoopTickOutcome, _ label: String) throws -> QuietMindOutcome {
            switch outcome {
            case .completed(let note): return try HostChange(note.map { "\(label) done: \($0)." } ?? "\(label) done.").outcome()
            case .skipped(let reason, _, let kind): return try HostChange("\(label) skipped: \(kind.words(reason)).", changed: false).outcome()
            case .failed(let reason): return (false, "\(label) failed: \(reason)." + Self.quietMindRetry, [:])
            }
        }
        func body(_ outcome: OrganismContinuityApplyOutcome, _ label: String) throws -> QuietMindOutcome {
            switch outcome.status {
            case .applied: return try HostWords("Body state \(label) and saved.").outcome()
            case .organismDisabled:
                return (false, (outcome.error ?? "Body signals are off.")
                    + " setting.set with setting settings.organism_kernel, value true turns them on.", [:])
            case .persistenceFailed:
                return (false, (outcome.error ?? "Body state was not saved.") + Self.quietMindRetry, [:])
            }
        }
        switch verb {
        case "why":
            return try await runtime.why(turn: input["turn"]?.scalarText, callerTurn: turn)
        case "reject", "undo":
            let seat: StudioCanonTurnProvenance
            switch StudioCanonSeatGate.liveTurnProvenance(turn: turn) {
            case .success(let provenance): seat = provenance
            case .failure(let refusal):
                return (false, "mind.\(verb): \(refusal.spoken). It is done from inside your own conversation, in your own turn.",
                        ["reason": .string(refusal.rawValue)])
            }
            if verb == "undo" {
                return try await runtime.undo(item: input["item"]?.scalarText, seat: seat)
            }
            let source = input["source"]?.scalarText ?? ""
            let outcome = try await runtime.rejectAssociation(
                source: source, turn: input["turn"]?.scalarText,
                always: input["always"] == .bool(true), seat: seat, callerTurn: turn)
            return try outcome.ok ? HostWords(outcome.detail).outcome() : (false, outcome.detail, ["source": .string(source)])
        case "think_now":
            return try background(await runtime.runMicrocycle(reason: "mind_run think_now"), "Thinking")
        case "workspace":
            guard case .bool(let enabled)? = input["value"] else {
                return (false, "mind.workspace takes value true or false.", [:])
            }
            do { try await runtime.setAblation("workspace", enabled: enabled) }
            catch {
                return (false, "The workspace setting could not be saved: \(error)" + Self.quietMindRetry, [:])
            }
            return try HostWords(enabled ? "Workspace included." : "Workspace excluded.").outcome()
        case "reflect":
            guard config.reflectiveCallsEnabled else {
                return (false, "Reflection is off. setting.set with setting settings.reflection, value true turns it on.", [:])
            }
            guard config.dailyReflectionCallBudget > 0 else {
                return (false, "Your daily reflection budget is 0. setting.set with setting settings.daily_reflection_budget, value 1 to 8 allows one.", [:])
            }
            let outcome = await runtime.runManualReflection()
            return try background(outcome, "Reflection")
        case "settle_body", "reset_body":
            let outcome = verb == "settle_body"
                ? await runtime.settleOrganismContinuityChecked()
                : await runtime.resetOrganismContinuityChecked()
            return try body(outcome, verb == "settle_body" ? "settled" : "reset")
        case "care":
            return try await moveCare(input, runtime: runtime, turn: turn)
        case "clear":
            switch await runtime.clearTransientState() {
            case .cleared:
                recordQuietMindDecision("mind.clear", input: input, dataRoot: dataRoot, turn: turn)
                return try HostWords("Thinking and body state cleared.").outcome()
            case .persistenceFailed(let why):
                return (false, "Nothing was cleared; the state was kept: \(why)." + Self.quietMindRetry, [:])
            case .partiallyCleared(let detail):
                return (false, detail, ["status": .string("failed"), "reason": .string("cognition_clear_partial"), "effects": .string("partial")])
            }
        default:
            return (false, "No mind_run button is called \(verb).", [:])
        }
    }

    @MainActor
    private static func moveCare(_ input: [String: JSONValue], runtime: NativeCognitionRuntime, turn: Turn) async throws -> QuietMindOutcome {
        func refused(_ reason: String, _ why: String) -> QuietMindOutcome {
            (false, "mind.care: \(why).", ["reason": .string(reason), "effects": .string("none")])
        }
        if case .failure(let refusal) = StudioCanonSeatGate.liveTurnProvenance(turn: turn) {
            return refused(refusal.rawValue, refusal.spoken + ". It is done from inside your own conversation, in your own turn")
        }
        guard let session = turn.session else {
            return refused(StudioCanonSeatGate.Refusal.noTurnIdentity.rawValue, "I need a conversation to record the change")
        }
        func words(_ key: String) -> String? { input[key]?.scalarText.trimmedNonEmpty }
        var move = CognitiveCareMove(source: "exchange:\(session)/\(turn.afterTurnOrigin?.messageId ?? turn.run)")
        move.care = words("care")
        move.attended = turn.careWakes.first?.careID ?? turn[WorkConversation.Wake.self]?.item.cares.first
        move.question = words("question")
        move.outside = words("outside")
        move.again = input["again"] == .bool(true)
        if move.again {
            guard move.question != nil else { return refused("no_question_for_again", "I need a question for my next free try") }
            move.look = turn[MindStream.ThoughtRun.self]?.look
        }
        move.folds = input["folds"] == .bool(true)
        move.answered = words("answered")
        move.which = words("which")
        move.shown = turn[CareNumbers.self]?.shown ?? [:]
        move.stance = words("stance")
        move.because = words("because")
        if let condition = input["unless"] {
            guard move.stance != nil, let text = condition.stringValue else {
                return refused("no_stance", "I need a stance and its exception in words")
            }
            move.unless = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        move.rests = input["rest"] == .bool(true)
        move.letsGo = input["let_go"] == .bool(true)
        guard move.changesQuestionOrStance || move.letsGo else { return refused("no_movement", "I need question, answered, stance with because, rest or let_go") }
        if move.letsGo && move.changesQuestionOrStance {
            return refused("contradictory_movement", "I can only use let_go on its own")
        }
        if move.question == nil {
            if move.folds { return refused("nothing_to_fold_into", "I need a question to fold the others into") }
            if move.outside != nil { return refused("no_question_for_outside", "I need a question for those outside words") }
        }
        let moved: CognitiveCareMove.Outcome?
        do { moved = try await runtime.moveOwnCare(move) }
        catch let refusal as CognitiveCareMoveRefusal {
            var answer = refused(refusal.reason, refusal.description(numberedBy: turn[CareNumbers.self]))
            switch refusal {
            case .whichQuestion(let care) where !care.questions.isEmpty: answer.fields["argument_path"] = .string("args.which")
            default: break
            }
            return answer
        }
        catch { return (false, "I couldn’t confirm the change to this care. \(error)." + Self.quietMindRetry, [:]) }
        return try ThreadEntry.reply(to: move, result: moved, numbers: turn[CareNumbers.self])
    }

    private static func quietMindBody() async throws -> QuietMindOutcome {
        let read: OrganBody?
        do { read = try await OrganBody.read() }
        catch { return (false, "Your body can't be read: the organ record is unreadable (\(error.localizedDescription))." + Self.quietMindRetry, [:]) }
        guard let body = read else {
            return (false, "Your body can't be read: the organ record is not installed in this process." + Self.quietMindRetry, [:])
        }
        let unreadable = body.unreadable.sorted { $0.key < $1.key }.map { UnreadOrgan(organ: $0.key, unreadable: $0.value) }
        let organs = body.lines.map { line in
            OrganEntry(organ: line.organ, line: line.words(now: body.at), outcome: line.latest.outcome.rawValue,
                at: NativeTimestampFormat.plainZulu(line.latest.at), deviation: line.deviation?.kind.rawValue,
                next: line.next.map { NativeTimestampFormat.plainZulu($0) })
        }
        let felt = organs.count { $0.deviation != nil }
        var detail = organs.isEmpty ? "I have no readable beats yet." : "I found \(felt) changes from the usual pattern across \(organs.count) organs."
        if !unreadable.isEmpty { detail += " Unreadable beats: \(unreadable.count)." }
        return try BodyAnswer(detail: detail, organs: organs, felt: organs.isEmpty ? nil : felt, unreadable: unreadable).outcome()
    }

    public static func recordQuietMindDecision(_ tool: String, input: [String: JSONValue], dataRoot: URL, turn: Turn) {
        BodyDecidedRow.post(turn: turn, requester: "Full Mac", tool: tool,
                              sessionID: input["__session_id"]?.scalarText, dataRoot: dataRoot)
    }
}
