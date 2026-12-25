import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AppToolExecutor+Evidence.swift` | Bind selected held reads to one Make version and compare each with a new read through the calling turn's door |

extension AppToolExecutor {
    static func selectedEvidence(_ selection: JSONValue, surface: String, turn: Turn) throws -> [MakeStudio.Evidence] {
        guard let names = selection.arrayValue, !names.isEmpty, turn.abilityID == nil,
              let held = ScriptObservations.current(turn)?.available(turn: turn, surface: surface) else {
            throw MakeStudio.Refusal(reason: "invalid_evidence", message: """
                I need the reads this rests on, made by a script this turn: each answer's dispatch_receipt_id, or its name in reads. Nothing was added.
                """)
        }
        return try names.enumerated().map { index, name in
            let parts = name.stringValue?.split(separator: "#", omittingEmptySubsequences: false) ?? []
            let row = parts.count == 2 ? Int(parts[1]) : nil
            guard let first = parts.first, parts.count == 1 || row != nil,
                  let read = held[String(first)] ?? held.values.first(where: { $0.receipt == String(first) }), !read.masked,
                  let call = read.source.objectValue, let fields = read.value.objectValue,
                  let coverage = read.stamp.objectValue?["coverage"]?.stringValue,
                  let (reference, _) = try MakeStudio.Evidence.reading(call, answer: fields, row: row, coverage: coverage) else {
                throw MakeStudio.Refusal(reason: "invalid_evidence", message: """
                    I couldn't pin checked[\(index)]. Give the dispatch_receipt_id of a chat.message or files.read text a script read this turn, \
                    or of trace.receipts or make.read evidence with #row (from 0). I can't use a masked or expired read. Nothing was added.
                    """)
            }
            return reference
        }
    }

    @concurrent static func readEvidence(_ address: String, input: [String: JSONValue], studio: MakeStudio,
                                         turn: Turn, execution: AppActionExecution) async -> JSONValue {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        let from = input["from"]?.integerValue.map { Int(clamping: $0) } ?? 0
        guard parts.count == 2, let number = Int(parts[1]), number > 0, MakeStudio.isRef(String(parts[0])), from >= 0,
              !["ref", "find", "since", "until", "kind"].contains(where: { input[$0] != nil }) else {
            return failure("invalid_input", "Pass evidence as ref@version with only an optional row to resume from.")
        }
        guard let perform = execution.perform, turn.doorPreview == nil else {
            return failure("door_unavailable", "I need the current turn's door to check the sources.")
        }
        let refs: [MakeStudio.Evidence]
        do {
            guard let version = try studio.readMeta(String(parts[0]))?.made(number) else {
                return failure("unknown_version", "I couldn't find that version in Make.")
            }
            guard let evidence = version.evidence else { return failure("no_evidence", "I kept no checks with this version.") }
            refs = evidence
        } catch { return failure("make_unreadable", error.localizedDescription) }
        guard from <= refs.count else { return failure("invalid_input", "This set has only \(refs.count) rows.") }
        let code = turn.reach.isCode
        let reader = turn.with(\.reach, .code(room: Reach.script))
        var rows: [JSONValue] = [], spent = 0
        var reading = execution
        reading.handsBack = true
        reading.localImageSink = nil
        for (index, ref) in refs.enumerated().dropFirst(from) {
            if Task.isCancelled { return failure("cancelled", "I stopped checking the sources.") }
            let (action, args) = ref.call
            let call = ChatToolSessionInjection.apply(toolName: "app", input: ["action": .string(action), "args": .object(args)],
                                                       sessionId: input["__session_id"]?.stringValue)
            let named = ["index": JSONValue.int(Int64(index)), "of": args["path"] ?? args["message_id"] ?? args["receipt_id"] ?? .null]
            var row = named.merging(["state": .string("unavailable")]) { value, _ in value }
            do {
                let receipt = try await TurnTraceContext.$automaticOrigin.withValue("body") {
                    try await perform("app", call, reader.with(\.invocationID, UUID().uuidString), reading)
                }
                let value = ToolResult.stepAnswer(receipt), fields = value.objectValue ?? [:]
                let error = fields["error_code"] ?? fields["failure_code"] ?? fields["reason"]
                if error == .string("file_changed") {
                    row["state"] = .string("changed")
                } else if error == .string("file_not_found"), fields["nearest_existing_ancestor"] != nil {
                    row["state"] = .string("gone")
                } else if action == "chat.message", fields["status"] == .string("not_found"),
                          fields["coverage"]?.objectValue?["complete"] == .bool(true) {
                    row["state"] = .string("gone")
                } else if ToolResult(receipt).outcome == .succeeded,
                          let (now, current) = try MakeStudio.Evidence.reading(call, answer: fields, row: nil,
                              coverage: ScriptObservations.coverage(receipt, value: value)) {
                    row["state"] = .string(ref.state(comparedWith: now))
                    row["coverage"] = .string(ref.coverage)
                    if now.coverage != ref.coverage { row["now"] = .string(now.coverage) }
                    if code {
                        row["value"] = current
                        row["action"] = .string(action)
                        row["args"] = .object(now.call.args)
                    }
                }
                let size = try JSONValue.object(row).serializedData(pretty: false).count + 1
                if code, size > turn.reach.room - spent {
                    if rows.isEmpty { return failure("evidence_too_large", "The checked window at row \(index) exceeds this script's room.") }
                    break
                }
                spent += size
            } catch {
                if Task.isCancelled { return failure("cancelled", "I stopped checking the sources.") }
                row = named.merging(["state": .string("unavailable")]) { value, _ in value }
            }
            rows.append(.object(row))
        }
        if Task.isCancelled { return failure("cancelled", "I stopped checking the sources.") }
        let end = from + rows.count
        var answer: [String: JSONValue] = ["status": .string("ok"), "evidence": .array(rows), "total": .int(Int64(refs.count))]
        if end < refs.count { answer["next_from"] = .int(Int64(end)) }
        return .object(answer)
    }
}
