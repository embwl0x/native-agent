import DeskCore
import Foundation
import MacNerves
import PersistenceCore
import SenseCore
// Blueprint: | `AppScriptRunner+AnswerForm.swift` | Program answer coverage and same-action continuation |

extension AppScriptRunner.Host {
    func answerForm(_ answer: JSONValue, input: [String: JSONValue], read: Bool, flatContinuation: JSONValue?) -> OwnedProgramAnswerForm? {
        let action = input["action"]?.stringValue.flatMap { try? resolved($0) }
        return answerForm(answer, action: action, input: input, read: read, flatContinuation: flatContinuation)
    }

    func answerForm(_ answer: JSONValue, action: AppAction?, input: [String: JSONValue], read: Bool,
                    flatContinuation: JSONValue?) -> OwnedProgramAnswerForm? {
        guard let fields = answer.objectValue, fields["form"] == nil, fields["more"] == nil else { return nil }
        guard let action else {
            return OwnedProgramAnswerForm(covers: nil, coverage: .unknown)
        }
        let key = action.answerKeys.first { fields[$0] != nil } ?? Self.shownKey(fields)
        let unknown = OwnedProgramAnswerForm(covers: key, coverage: .unknown)
        guard key != nil || !action.answerKeys.isEmpty else { return unknown }
        if fields["pages_read"] == .int(0), fields["reading_complete"] == .bool(false) {
            return .init(covers: key, coverage: .partial("The answer budget left no room to read this page."))
        }
        if key != nil, fields["select_missing"]?.arrayValue?.isEmpty == false {
            return .init(covers: key, coverage: .partial("Some selected fields were not in the retained answer."))
        }
        guard let key, let value = fields[key], value != .null else { return unknown }
        let preview = fields["status"] == .string("preview") || fields["status"] == .string("would") || fields["execution"] == .string("preview")
            || fields["dry_run"] == .bool(true) || fields["dryRun"] == .bool(true)
        let recovery = action.id == "result.page"
        let covered = value.objectValue ?? [:]
        let rows = (value.arrayValue ?? covered.values.compactMap(\.arrayValue).flatMap { $0 }).compactMap(\.objectValue)
        let siblingLists = !recovery && value.objectValue != nil && fields.values.contains { $0.arrayValue != nil }
        let envelope = fields.filter { name, _ in
            if siblingLists, (["has_more", "next", "next_call", "next_read", "read_more"] + AppToolExecutor.doorOnward).contains(name) { return false }
            guard let sibling = AppToolExecutor.doorNamedList(name), sibling != key else { return true }
            return fields[sibling] == nil
        }
        let args = input["args"]?.objectValue ?? [:]
        let candidate = continuation(action: action.id, args: args, envelope: envelope, covered: recovery ? [:] : covered,
                                     singleRow: !recovery && value.arrayValue?.count == 1 ? rows.first : nil,
                                     flat: siblingLists ? nil : flatContinuation)
        let next: (action: String, args: [String: JSONValue])? = candidate.flatMap { candidate in
            read && !preview && candidate != args && action.readOnly(args: args) && action.readOnly(args: candidate) ? (action.id, candidate) : nil
        }
        let heldCoverage = fields["execution"] == .string("held") ? fields["held"]?.objectValue?["coverage"] : nil
        let namedHasMore = [envelope[key + "_has_more"], envelope["has_more_" + key]]
        let status = fields["status"]?.stringValue ?? ""
        let held: String? = heldCoverage == .string("clipped") ? "The held result was clipped to what was retained." : nil
        let clipping = Self.reason([envelope, covered], rows, Self.cut) ?? held
        let named: [(said: Bool, why: String)] = [
            (namedHasMore.contains(.bool(true)), "More \(Self.words(key)) remain than this answer holds."),
            (fields["timed_out"] == .bool(true), "The owner ran out of time before it finished."),
            (["partial", "incomplete"].contains(status), "The owner reports its status as \(status)."),
            (heldCoverage == .string("partial") && ![envelope, covered].contains(where: Self.complete), "The held result is partial."),
        ]
        let shortfall = Self.reason([envelope, covered], rows, Self.short) ?? named.first { $0.said }?.why
        let coverage: OwnedProgramAnswerForm.Coverage
        if let clipping {
            coverage = .partial(clipping)
        } else if next != nil {
            coverage = .partial("More of this answer remains.")
        } else if let shortfall {
            coverage = .partial(shortfall)
        } else if [envelope, covered].contains(where: Self.complete) || namedHasMore.contains(.bool(false)) || action.saysWhole(key, in: fields) {
            coverage = .complete
        } else {
            coverage = .unknown
        }
        return .init(covers: key, coverage: coverage, continuation: next)
    }

    private static let envelope = ActionAnswers.receipt.union(["next", "next_call", "next_read", "read_more", "coverage", "held", "argument_notes",
        ToolResult.receiptSideEffects, ToolResult.receiptUnderlyingCall] + AppToolExecutor.doorPaging + AppToolExecutor.doorWhole
        + AppToolExecutor.partRunReceipt)

    private static func shownKey(_ fields: [String: JSONValue]) -> String? {
        let rows = fields.filter { name, value in
            !envelope.contains(name) && AppToolExecutor.doorNamedList(name) == nil && ActionAnswers.named(name)
                && value.arrayValue?.isEmpty == false && value.arrayValue?.allSatisfy { $0.objectValue != nil } == true
        }
        return rows.count == 1 ? rows.first?.key : nil
    }

    private static func reason(_ scopes: [[String: JSONValue]], _ rows: [[String: JSONValue]],
                               _ read: ([String: JSONValue]) -> String?) -> String? {
        if let clause = scopes.compactMap(read).first { return sentence(clause) }
        return rows.compactMap(read).first.map { sentence($0 + ", in one of its rows") }
    }

    private static func sentence(_ clause: String) -> String {
        clause.prefix(1).uppercased() + String(clause.dropFirst()) + "."
    }

    private static func words(_ key: String) -> String {
        key.split(separator: "_").joined(separator: " ")
    }

    private static let positions: [(field: String, argument: String)] = [("next_offset", "offset"), ("next_cursor", "cursor"), ("next_page", "page")]

    private static func moreRemains(_ fields: [String: JSONValue]) -> String? {
        if fields["has_more"] == .bool(true) || fields["next"]?.objectValue != nil { return "more remains past this part" }
        if let position = positions.first(where: { cursor(fields[$0.field]) != nil }) {
            return "the owner gave a \(words(position.field)) to read on"
        }
        if fields["sense_more"]?.nonblankString != nil { return "the sense has more to read" }
        if scrollbackBoundary(fields) != nil { return "earlier messages remain before this read" }
        if let offset = fields["offset"]?.integerValue, let total = fields["total_chars"]?.integerValue,
           let code = fields["code"]?.stringValue, offset >= 0, total >= offset, total - offset > Int64(code.count) {
            return "the source goes on past character \(offset + Int64(code.count)) of \(total)"
        }
        return nil
    }

    private static func cursor(_ value: JSONValue?) -> JSONValue? {
        guard let value, value != .null, value != .string(""), value != .bool(false) else { return nil }
        return value
    }

    private static func scrollbackBoundary(_ fields: [String: JSONValue]) -> JSONValue? {
        guard fields["selected_message"] == nil else { return nil }
        return fields["earlier_before"]?.nonblankString.map(JSONValue.string)
    }

    private func continuation(action: String, args: [String: JSONValue], envelope: [String: JSONValue], covered: [String: JSONValue],
                              singleRow: [String: JSONValue]?, flat: JSONValue?) -> [String: JSONValue]? {
        if let more = envelope["sense_more"]?.stringValue, let next = try? JSONValue.parse(Data(more.utf8)).objectValue {
            return next
        }
        if let before = Self.scrollbackBoundary(covered) {
            return args.merging(["history_before": before]) { _, next in next }
        }
        let scopes: [(fields: [String: JSONValue], flat: JSONValue?, row: Bool)] =
            [(covered, envelope["next_call"] ?? flat, false), (envelope, flat, false)] + (singleRow.map { [($0, nil, true)] } ?? [])
        for (fields, flat, row) in scopes where Self.moreRemains(fields) != nil {
            if let next = fields["next"]?.objectValue { return next }
            let pointers = [fields["next_call"] ?? flat, fields["next_read"], fields["read_more"]]
            for pointer in pointers {
                if let next = pointerArguments(pointer, for: action) { return next }
            }
            if pointers.contains(where: { $0.map(ToolNameAliases.appPointer)?.objectValue?["tool"] == .string("app") }) { return nil }
            for (field, argument) in Self.positions {
                guard !row, let cursor = Self.cursor(fields[field]) else { continue }
                var next = args
                next[argument] = cursor
                if action == "chat.message" {
                    guard let message = envelope["message_id"], let session = envelope["session_id"] else { return nil }
                    next["message_id"] = message
                    next["session_id"] = session
                }
                return next
            }
        }
        return nil
    }

    private func pointerArguments(_ pointer: JSONValue?, for action: String) -> [String: JSONValue]? {
        guard let pointer = pointer.map(ToolNameAliases.appPointer)?.objectValue, pointer["tool"] == .string("app"),
              let input = pointer["input"]?.objectValue, input["action"] == .string(action) else { return nil }
        if input.count == 1 { return [:] }
        return input["args"]?.objectValue
    }

    private static func cut(_ fields: [String: JSONValue]) -> String? {
        let bytes = fields["omitted_bytes"]?.integerValue ?? 0
        if fields["full_result_retained"] == .bool(false) {
            return "only the head of a larger result was retained" + (bytes > 0 ? "; \(bytes) bytes were cut" : "")
        }
        if bytes > 0 { return "\(bytes) bytes were cut from the result" }
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            if key == "truncated" || key.hasSuffix("_truncated") {
                if let named = value.arrayValue, !named.isEmpty {
                    return "the owner cut " + named.map { $0.scalarText ?? "a field" }.joined(separator: ", ")
                }
                if value == .bool(true) { return shortened(key, "_truncated") }
            } else if value == .bool(true), key == "clipped" || key.hasSuffix("_clipped") {
                return shortened(key, "_clipped")
            } else if value == .bool(true), key == "text_has_more" {
                return "the text goes on past what was read"
            }
        }
        return nil
    }

    private static func shortened(_ key: String, _ suffix: String) -> String {
        let name = key.hasSuffix(suffix) ? words(String(key.dropLast(suffix.count))) : ""
        return name.isEmpty ? "part of this answer was cut short" : "the \(name) field was cut short"
    }

    private static func short(_ fields: [String: JSONValue]) -> String? {
        if let more = moreRemains(fields) { return more }
        if fields["partial"] == .bool(true) { return "the owner marks it partial" }
        if fields["reading_complete"] == .bool(false) { return "the reading did not finish" }
        if fields["total_is_complete"] == .bool(false) { return "the total is not known to be complete" }
        if let omitted = fields["omitted"]?.integerValue, omitted > 0 { return "\(omitted) more were left out" }
        if let coverage = fields["coverage"]?.stringValue, ["partial", "incomplete"].contains(coverage) {
            return "the owner's coverage is \(coverage)"
        }
        if let coverage = fields["coverage"]?.objectValue, (coverage["complete_in_declared_scope"] ?? coverage["complete"]) == .bool(false) {
            return gaps(coverage)
        }
        if fields["more_matches_in_page"] == .bool(true) { return "more matches remain in this page" }
        if fields["at_limit"] == .bool(true) || fields["limit_reached"] == .bool(true) { return "the read stopped at its limit, so more may exist" }
        if let extra = fields.keys.sorted().first(where: { $0.hasPrefix("additional_") && fields[$0] == .bool(true) }) {
            return "more \(words(String(extra.dropFirst("additional_".count)))) exist than are shown"
        }
        if let images = fields["more_images"]?.arrayValue, !images.isEmpty { return "\(images.count) more images remain to read" }
        if let field = AppToolExecutor.doorOnward.first(where: { !["earlier_before", "continuation"].contains($0) && cursor(fields[$0]) != nil }) {
            return "the owner gave a \(words(field)) to read on"
        }
        return nil
    }

    private static func gaps(_ coverage: [String: JSONValue]) -> String {
        let named = coverage.keys.sorted().compactMap { key -> String? in
            guard !["complete", "complete_in_declared_scope", "scope"].contains(key), let value = coverage[key] else { return nil }
            if value == .bool(true) { return words(key) }
            if let count = value.integerValue, count > 0 { return "\(words(key)) \(count)" }
            if let listed = value.arrayValue, !listed.isEmpty { return words(key) + " " + listed.compactMap(\.scalarText).joined(separator: ", ") }
            return nil
        }
        return "the owner's coverage is incomplete" + (named.isEmpty ? "" : ": " + named.joined(separator: "; "))
    }

    private static func complete(_ fields: [String: JSONValue]) -> Bool {
        let coverage = fields["coverage"]?.objectValue
        return fields["has_more"] == .bool(false) || fields["reading_complete"] == .bool(true)
            || fields["coverage"] == .string("complete") || (coverage?["complete_in_declared_scope"] ?? coverage?["complete"]) == .bool(true)
    }
}
