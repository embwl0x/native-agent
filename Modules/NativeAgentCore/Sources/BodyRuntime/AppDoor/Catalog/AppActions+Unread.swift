import Foundation
import PersistenceCore
import NativeAgentCore
import SenseCore
import MacNerves
// Blueprint: | `AppActions+Unread.swift` | A field a program reads that no answer of the action has, named with its line and what the action does answer |

extension AppActions {
    private static let everyAnswer: Set<String> = AppScriptRunner.Host.envelope.filter { AnswerName($0).stringValue == $0 }.union(["form", "more", "receipts", "result", "returned", "said", "guide", "note",
        "hint", "page", "page_version", "undo", "failed", "completed", "unrun", "made_record_unavailable", "detail", "reason", "error", "error_code",
        "failure_code", "message", "remedy", "try_instead", "retryable", "argument_path", "accepted", "recovery_hint", "sent", "terminal", "ran",
        "not_run_status", "approval_id", "interaction_id", "dry_run", "preview", "would_status", "checks_not_run", "result_handle", "undo_unavailable",
        "readback_failure", "readback_note", "sense_place", "sense_provenance", "sense_growth", "sense_page", "sense_more", "folded", "things", "raw",
        "changed", "untrusted_remote_data"])

    static func told(_ fields: [String: JSONValue], as answer: any DoorAnswer.Type) throws -> [String: JSONValue] {
        let form = try AnswerForm.of(answer)
        guard !form.isOpen else { return fields }
        let names = everyAnswer.union(form.names)
        return Dictionary(fields.map { (AnswerName($0.key).stringValue, $0.value) }) { own, _ in own }
            .filter { names.contains($0.key) && $0.value != .null }
    }

    static func unread(_ field: String, in form: AnswerForm) -> String? {
        guard !form.isOpen, !form.reading([field]), !everyAnswer.contains(field) else { return nil }
        let now = AnswerName(field).stringValue
        if now != field, form.reading([now]) { return "\(field) is \(now) now" }
        return "no answer has \(field). It returns \(form.spelled(limit: 600))"
    }

    static func unread(in analysis: OwnedProgram.Analysis, dataRoot: URL, turn: Turn?) throws -> [(call: String, line: Int, problem: String, field: String, span: [Int])] {
        let read = try analysis.reads.map { read in
            (read, problem: (try action(read.call, dataRoot: dataRoot, turn: turn)?.answerForm).flatMap { unread(read.field, in: $0) })
        }
        let known = Set(read.flatMap { $0.problem == nil ? $0.0.either : [] })
        return read.compactMap { read, problem in
            guard let problem, known.isDisjoint(with: read.either + read.asking) else { return nil }
            return (read.call, read.line, problem, read.field, read.span)
        }
    }

    static func unreadWords(in analysis: OwnedProgram.Analysis, dataRoot: URL, turn: Turn?) throws -> String? {
        try unread(in: analysis, dataRoot: dataRoot, turn: turn).first.map { "Line \($0.line), \($0.call): \($0.problem)." }
    }
}
