import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `ReceiptSteps+Crossed.swift` | A bounded account of the changes in an open act, from the redacted receipt before clipping. Only Mail can say which address it accepted |

extension ReceiptSteps {
    static func crossed(tool: String, input: Fields, result: Fields, steps: Self?, invocation: String, turn: Turn) -> TranscriptQuietLine? {
        guard input["preview"] != .bool(true) else { return nil }
        let rows: [Step]
        if let steps { rows = steps.rows }
        else {
            if tool == "app" {
                guard let id = input["action"]?.nonblankString else { return nil }
                rows = [Step(id, args: input["args"]?.objectValue ?? [:], fields: result)]
            } else {
                let id = ToolNameAliases.appAction(tool, input: input) ?? tool
                rows = [Step(id, args: input, fields: result)]
            }
        }
        var outcomes: [String] = [], skipped: [String] = []
        var seen = Set<String>(), repeated = Set<String>()
        for step in rows {
            if let address = step.mailAddress, !seen.insert(address).inserted { repeated.insert(address) }
        }
        for step in rows {
            guard var words = step.crossedWords(turn: turn) else { continue }
            if let n = step.n, let address = step.mailAddress, repeated.contains(address) {
                words = "Step \(n) · " + words
            }
            if step.skipped { skipped.append(words) } else { outcomes.append(words) }
        }
        guard !outcomes.isEmpty || !skipped.isEmpty else { return nil }
        let missing = steps?.omitted ?? 0
        if missing > 0 { outcomes.append("I couldn't verify \(missing) other " + (missing == 1 ? "step." : "steps.")) }
        let lines = outcomes + skipped
        let id = "crossed-" + invocation
        let lead = steps == nil ? "" : "In that batch · "
        let words = lead + lines.joined(separator: " ")
        if words.count <= 180 || lines.count == 1 { return .init(id: id, words: words) }
        let rest = lines.count - min(12, lines.count)
        let detail = lines.prefix(12).joined(separator: "\n") + (rest > 0 ? "\n\(rest) more steps aren't shown." : "")
        let count = lines.count - (missing > 0 ? 1 : 0) + missing
        return .init(id: id, words: lead + "\(count) steps · " + (lines.first ?? ""), detail: detail)
    }
}

extension ReceiptSteps.Step {
    private static func address(_ value: JSONValue?) -> String? {
        let one = value?.arrayValue
        let single = one?.count == 1 ? one?.first?.stringValue : value?.stringValue
        guard let text = single,
              text.utf8.count <= 100, text.split(separator: "@", omittingEmptySubsequences: false).count == 2,
              !text.hasPrefix("@"), !text.hasSuffix("@"),
              text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_+@".contains($0)) }),
              ChatSecretRedactor.redactText(text) == text else { return nil }
        return text
    }

    fileprivate var mailAddress: String? {
        guard call == "mail.send" || call == "mail.reply" else { return nil }
        let result = fields["result"]?.objectValue ?? fields
        let address = result["accepted"] == .bool(true) ? result["to"] : args["to"]
        return Self.address(address)?.lowercased()
    }

    fileprivate func crossedWords(turn: Turn) -> String? {
        guard !read, fields["read_only"] != .bool(true), fields["execution"] != .string("preview"),
              fields["status"] != .string("preview"), args["preview"] != .bool(true) else { return nil }
        let number = n.map { "step \($0)" } ?? "that action"
        if call == "mail.send" || call == "mail.reply" {
            let reply = ToolResult(.object(fields))
            if case .waitingOnPermission = reply.recordedActivityVerdict { return nil }
            guard !reply.isWaitingInteraction else { return nil }
            let result = fields["result"]?.objectValue ?? fields
            let to = Self.address(result["to"])
            let target = Self.address(args["to"])
            let unknown = "I can't tell whether Mail accepted " + (target.map { "the email to \($0)" } ?? number) + "."
            if skipped {
                guard result["accepted"] == nil, !changed, fields["effects"] == nil || fields["effects"] == .string("none") else { return unknown }
                return "I didn't start " + (target.map { "the email to \($0)" } ?? number) + "."
            }
            let verb = result["action"]?.stringValue
            let sent = call == "mail.send" ? verb == "sent" || verb == "send" : verb == "sent_reply" || verb == "reply"
            if sent, result["accepted"] == .bool(true), let to, result["cc"] == .array([]),
               result["bcc_count"]?.exactIntegerValue == 0, result["status"] == .string("completed"),
               fields["execution"] != .string("not_run"), fields["effects"] != .string("none"),
               fields["changed"] != .bool(false), !uncertain, !reply.outcome.isFailure {
                return "Mail accepted the email to \(to)."
            }
            if result["accepted"] == .bool(false), !changed, result["reason"] == .string("mail_refused_send") { return "Mail declined \(number)." }
            if fields["execution"] == .string("not_run"), landing == nil { return nil }
            return unknown
        }
        guard let landing, let binding = try? AppActionBinding.binding(call, turn: turn),
              !binding.readOnly(args: args), binding.toolClass != .read else { return nil }
        let name = ChatTranscriptEvidenceRendering.Work.line(ChatSecretRedactor.redactText(call), 64)
        let step = n.map { "step \($0) (\(name))" } ?? name
        switch landing {
        case .skipped: return "I didn't start \(step)."
        case .landed where !uncertain && fields["effects"] != .string("partial"): return "I made a change with \(step)."
        case .landed, .unsure: return "I couldn't confirm the full effect of \(step)."
        case .failed: return nil
        }
    }
}
