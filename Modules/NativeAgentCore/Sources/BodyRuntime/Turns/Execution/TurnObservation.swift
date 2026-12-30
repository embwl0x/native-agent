import Foundation
import DeskCore
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `TurnObservation.swift` | Turn observations and one evidence-only helper report correction |

enum TurnObservation {
    enum Kind {
        case arrival
        case crossedAnswer
        case cut(arrivalRead: Bool, kept: Int)
        case lengthLimit(chars: Int)
        case draftLimit(bytes: Int)
        case boundary(LLMToolBoundaryReason)
        case malformedCall(why: String)
        case helperReport(fields: String)
        case unanswered
        case restarted(moved: Bool, stepsDone: Int, unknownStep: Int?, landed: [String], started: [String])
        case healed(from: String, to: String, why: String)
    }

    static func correctedDraft(in log: [JSONValue]) -> Bool {
        log.contains { row in
            guard let event = row.objectValue?["event"]?.objectValue else { return false }
            return event["type"] == .string("observation") && event["draft_bytes"] != nil
        }
    }

    static let crossedDraft = "Unsent. Give only what’s still needed, reattaching files, or end silently."

    static func text(_ kind: Kind) -> String {
        let happened: String
        switch kind {
        case .crossedAnswer:
            happened = crossedDraft
        case .arrival:
            happened = "Answer the new messages above together."
        case .cut(let arrivalRead, _):
            happened = "A message cut this round short. None of its calls ran." + (arrivalRead
                ? " Answer the new messages above together."
                : " No new message was read. Continue from what you have.")
        case .draftLimit(let bytes):
            happened = """
                One unfinished tool input reached \(bytes) bytes. No calls from this round ran. Use results you have, answer now if done, \
                or send a smaller step under \(ModelRoundKernel.DraftLimit.bytes) bytes. Another oversized draft ends this turn.
                """
        case .lengthLimit(let chars):
            happened = """
                Your reply reached the provider's length limit after \(chars) characters; no calls from that reply ran. Continue with a shorter reply \
                or a complete call.
                """
        case .boundary(let reason):
            switch reason {
            case .outputLimit:
                happened = """
                    Your reply reached the provider's length limit; complete calls were kept and the unfinished suffix discarded. Read their results, \
                    then continue with a shorter reply.
                    """
            case .interrupted:
                happened = """
                    The provider stream was interrupted and its unfinished end discarded. Read the results of any calls that ran, then continue \
                    the unfinished work.
                    """
            case .fabricatedResult:
                happened = "Your reply invented a result and was cut before it. Use only returned results; call the action if evidence is still needed."
            case .refusal:
                happened = """
                    The provider's safety layer refused the reply; complete calls before it were kept and the rest discarded. Offer an allowed \
                    alternative if one serves the request; otherwise explain the refusal and stop. Do not rephrase or split calls to bypass it.
                    """
            }
        case .helperReport(let fields):
            happened = "The report needs a correction. Use the evidence above. No tools. " + fields
        case .unanswered:
            happened = """
                That round came back empty, and what opened this turn is still waiting. Do what it asks, or say what came of it: words said before the last step only opened the answer.
                """
        case .malformedCall(let why):
            happened = "The call was malformed: \(line(why)); no calls from that reply ran. Correct the call using this conversation's format."
        case .restarted(let moved, let steps, let unknown, let landed, let started):
            happened = (moved ? "The account or model you think with changed after step \(steps); you go on from there." : "The app restarted after step \(steps).")
                + (landed.isEmpty ? "" : " I already ran " + summary(landed) + " (landed).")
                + (unknown.map { " Step \($0)'s effect is unknown." } ?? "")
                + (started.isEmpty ? "" : "\n" + started.joined(separator: "\n"))
                + "\nOversize results from before that still read through result.page."
                + " Calls without receipts may have taken effect; inspect their affected state before repeating them."
        case .healed(let from, let to, let why):
            happened = "The agent's turn part \(from) failed (\(line(why))); the stem swapped in \(to) and replayed this turn's log through it."
        }
        return "[turn.observation reason=\(code(kind))] " + happened + " Do not repeat completed work or delivered prose."
    }

    struct ActionNames {
        static let unlisted = "an unlisted action"
        let actions: [AppAction]

        func action(_ candidate: String?) -> String {
            guard let candidate, let listed = AppActions.action(candidate, in: actions) else { return Self.unlisted }
            return listed.id
        }

        func tool(_ name: String) -> String {
            name == "app" ? "app" : action(ToolNameAliases.appAction(name) ?? name)
        }

        func input(_ value: JSONValue) -> JSONValue {
            switch value {
            case .object(var fields):
                if let id = fields["action"] { fields["action"] = .string(action(id.stringValue)) }
                if let args = fields["args"], MacInjectionArgRedaction.withheldArgumentReason(in: args) != nil {
                    fields["args"] = .string("[withheld]")
                }
                if let steps = fields["actions"] { fields["actions"] = input(steps) }
                return .object(fields)
            case .array(let steps): return .array(steps.map(input))
            default: return value
            }
        }
    }

    private struct Dispatch {
        let id: String
        let parent, invocation: String?
        let action: String
        let at: Date
        let status: String?
        let fields: [String: JSONValue]

        init?(_ event: TurnTraceEvent, names: ActionNames) {
            guard event.kind == "tool.dispatch", let fields = event.payload.objectValue,
                  let id = fields["callID"]?.nonblankString, let phase = fields["phase"]?.stringValue,
                  phase == "begin" || phase == "end" else { return nil }
            let receipt = fields["receipt"]?.objectValue
            self.id = id
            self.fields = fields
            parent = fields["parentId"]?.nonblankString
            invocation = fields["invocationID"]?.nonblankString
            action = names.action(receipt?["action"]?.stringValue)
            at = event.ts
            let verdict = fields["status"] == .string("ok") ? receipt?["resultClass"] : fields["status"]
            switch verdict?.stringValue {
            case "succeeded", "preview", "waiting", "cancelled", "failed", "refused", "timeout":
                status = phase == "end" ? verdict?.stringValue : nil
            default: status = phase == "end" ? "unknown" : nil
            }
        }
    }

    static func interruptions(_ calls: [TurnProgram.StartedCall], names: ActionNames, turn: Turn) async -> [String] {
        guard !calls.isEmpty else { return [] }
        let read = try? await TurnTracePersistLane(dataRootOverride: turn.dataRoot).events(
            .init(subjects: [turn.id], kinds: ["tool.dispatch", "turn.interrupted", TurnTraceEvent.dispatchSettledKind]))
        let events = read?.events.filter { $0.turnId == turn.id } ?? []
        let stops = events.filter { $0.kind == "turn.interrupted" }.map(\.ts).sorted()
        let dispatches = events.compactMap { Dispatch($0, names: names) }
        let ends = Dictionary(dispatches.filter { $0.status != nil }.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let roots = dispatches.filter { $0.parent == nil && $0.fields["automaticOrigin"] == nil }
        let now = Date()
        func timing(_ start: Date?, until boundary: (Date, String)?) -> String {
            guard let start else { return "" }
            let stop = stops.first { $0 >= start }
            let (end, label) = boundary ?? (stop ?? now, stop == nil ? "to recovery" : "to interruption")
            let interval = end.timeIntervalSince(start)
            let stamp = " at " + start.ISO8601Format()
            guard interval >= 0 else { return stamp }
            let seconds = Int(interval)
            let elapsed = seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m" + (seconds % 60 == 0 ? "" : " \(seconds % 60)s")
            return stamp + ", \(elapsed) \(label)"
        }
        var lines: [String] = []
        var claimed: Set<String> = []
        for call in calls.prefix(3) {
            let matching = roots.filter { row in
                guard !claimed.contains(row.id) else { return false }
                if let id = call.invocationID { return row.invocation == id }
                guard row.status == nil, row.fields["name"] == .string(call.name),
                      let raw = row.fields["args"]?.stringValue,
                      case .object(let args)? = try? JSONValue.parse(Data(raw.utf8)) else { return false }
                return args.filter { !$0.key.hasPrefix("__") } == call.input.filter { !$0.key.hasPrefix("__") }
            }
            let root = Set(matching.map(\.id)).count == 1 ? matching.first : nil
            let end = root.flatMap { ends[$0.id] }
            let settled = (call.invocationID ?? root?.invocation).flatMap { id in
                events.first { $0.kind == TurnTraceEvent.dispatchSettledKind && $0.payload.objectValue?["invocationID"] == .string(id) }
            }
            let began = matching.first { $0.id == root?.id && $0.status == nil }?.at
            let boundary = end.map { ($0.at, "to receipt") } ?? settled.map { ($0.ts, "to settlement") }
            let when = timing(began ?? call.startedAt, until: boundary)
            let name = label(call, names: names, turn: turn)
            let start = began == nil ? "start logged" : "started"
            var words = end == nil && settled == nil ? "No receipt for \(name), \(start)\(when)." : "\(name) \(start)\(when)."
            if let status = end?.status { words += " Dispatch ended (\(status))." }
            if settled != nil { words += " Settlement recorded." }
            if let root {
                claimed.insert(root.id)
                let children = dispatches.filter { $0.parent == root.id }
                let receipts = children.reversed().compactMap { row -> String? in
                    guard let status = row.status else { return nil }
                    if status == "cancelled" || status == "unknown" || status == "timeout",
                       let begin = children.first(where: { $0.id == row.id && $0.status == nil }) {
                        return row.action + " (\(status), started" + timing(begin.at, until: (row.at, "to receipt")) + ")"
                    }
                    return row.action + " (\(status))"
                }
                let pending = children.filter { $0.status == nil && ends[$0.id] == nil }.sorted { $0.at > $1.at }
                if !receipts.isEmpty { words += " Receipts for " + summary(receipts) + "." }
                if !pending.isEmpty {
                    let parent = end.map { ($0.at, "to parent completion") } ?? settled.map { ($0.ts, "to parent settlement") }
                    let missing = pending.map { clipped($0.action, 64) + ", started" + timing($0.at, until: parent) }
                    words += " No receipt for " + summary(missing, limit: 150) + "."
                }
            }
            lines.append(words)
        }
        if calls.count > lines.count { lines.append("\(calls.count - lines.count) more calls omitted.") }
        if read?.isClean != true { lines.append("Dispatch history is incomplete.") }
        return lines
    }

    private static func label(_ call: TurnProgram.StartedCall, names: ActionNames, turn: Turn) -> String {
        let tool = names.tool(call.name)
        guard tool != ActionNames.unlisted else { return tool }
        let safe = MacInjectionArgRedaction.redacted(tool: call.name, input: call.input, turn: turn)
        let input = ChatSecretRedactor.redactValue(names.input(.object(safe)))
        let text = (try? input.serialize(pretty: false)) ?? "{}"
        return clipped(tool, 72) + " " + clipped(text, 400)
    }

    private static func clipped(_ text: String, _ limit: Int) -> String {
        let safe = line(ChatSecretRedactor.redactText(text))
        return String(safe.prefix(limit)) + (safe.count > limit ? "…" : "")
    }

    private static func summary(_ names: [String], limit: Int = 180) -> String {
        clipped(names.joined(separator: ", "), limit)
    }

    static func code(_ kind: Kind) -> String {
        switch kind {
        case .crossedAnswer: "crossed_answer"
        case .arrival, .cut: "turn_arrival"
        case .lengthLimit: "reply_length_limit"
        case .draftLimit: "tool_draft_limit"
        case .boundary(let reason):
            switch reason {
            case .outputLimit: "reply_output_limit"
            case .interrupted: "reply_interrupted"
            case .fabricatedResult: "reply_fabricated_result"
            case .refusal: "reply_safety_refusal"
            }
        case .malformedCall: "malformed_call"
        case .helperReport: "helper_report"
        case .unanswered: "unanswered"
        case .restarted(let moved, _, _, _, _): moved ? "turn_moved" : "turn_restarted"
        case .healed: "turn_part_healed"
        }
    }

    static func apply(_ kind: Kind, kept: String = "", to conversation: inout [LLMMessage], surface: String, turn: Turn) {
        if !kept.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            conversation.append(.assistantText(kept))
        }
        TurnEngine.appendStructuredUserNudge(text(kind), to: &conversation)
        record(kind, kept: kept, surface: surface, turn: turn)
    }

    static func record(_ kind: Kind, kept: String = "", surface: String, turn: Turn) {
        let keptCharacters = if case .cut(_, let count) = kind { count } else { kept.count }
        TurnTraceBus.fireFromContext(kind: "turn.observation", surface: surface, payload: .object([
            "reason": .string(code(kind)),
            "text": .string(text(kind)),
            "keptCharacters": .int(Int64(keptCharacters)),
        ]), turn: turn)
    }

    private static func line(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}
