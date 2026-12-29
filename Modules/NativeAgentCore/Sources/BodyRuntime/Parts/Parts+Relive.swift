import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MindCore
// Blueprint: | `Parts+Relive.swift` | Try a saved edit against recent runs without a live host and return a short comparison with its result page |

extension Parts {
    func reliveTurn(_ file: AbilityStore.File, changed: JSONValue, receipt: [String: JSONValue], turn: Turn?) async -> [String: JSONValue] {
        let names = Set(JSONValue.stringArray(changed)).intersection(["weigh", "chooseHour"])
        guard !names.isEmpty else { return receipt }
        let program = OwnedProgram(kind: .turn, id: file.id, version: file.bodyDigest, source: file.body, entry: .run)
        return await relive(program, receipt: receipt, functions: names, turn: turn)
    }

    @concurrent func relive(_ program: OwnedProgram, receipt: [String: JSONValue], createdAt: Date? = nil,
                            functions: Set<String> = [], turn: Turn?) async -> [String: JSONValue] {
        guard program.entry.callable, !Task.isCancelled, turn?.untrustedSteering != true else { return receipt }
        let runs: [PastRun]
        var saved = receipt
        do { runs = try await recentRuns(program, createdAt: createdAt, functions: functions) }
        catch {
            saved["comparison"] = .string("I couldn't read the recent runs.")
            return saved
        }
        guard !runs.isEmpty else { return receipt }
        let runner = OwnedProgramRunner(dataRoot: root).rehearsal()
        let end = ContinuousClock.now.advanced(by: .milliseconds(800))
        var cases: [JSONValue] = []
        var same = 0
        for run in runs {
            guard !Task.isCancelled, ContinuousClock.now < end else { break }
            let finding: PastRun.Finding
            if program.isPart, !run.isWake, run.input.schemaProblem(schema: program.schema) != nil {
                finding = .init(what: "input no longer accepted")
            } else {
                let result = await runner.run(program, input: run.input, preview: false, replay: .init(history: run.calls),
                    host: TurnWeigh.Host(), execution: .init(turn: nil, surface: "rehearsal", deadlines: OperationDeadlines()))
                guard !Task.isCancelled, let compared = run.finding(result, version: program.version) else { break }
                finding = compared
            }
            let date = NativeTimestampFormat.fractionalZulu(run.detail.at)
            var row: [String: JSONValue] = ["run": .int(run.detail.seq), "at": .string(date),
                "source": .string(run.detail.kind), "change": .string(finding.what)]
            if finding.what == "same" { same += 1 }
            else {
                row["name"] = .string(run.name(defaultingTo: program.id))
                row["then"] = finding.before
                row["now"] = finding.after
            }
            cases.append(.object(row))
        }
        let count = cases.count, changed = count - same
        let total = runs.count == 1 ? "1 real run" : "\(runs.count) real runs"
        var line = count == runs.count ? "Tried on \(total)." : "Stopped after \(count) of \(total)."
        if count > 0 { line += changed == 0 ? " No change." : " \(same) the same. \(changed) changed." }
        if changed > 3 { line += " \(changed - 3) more in result.page." }
        var summary: [String: JSONValue] = ["summary": .string(line)]
        if !cases.isEmpty, !Task.isCancelled {
            let report: JSONValue = .object(["ability": .string(program.id), "version": .string(program.version),
                "summary": .string(line), "cases": .array(cases)])
            do {
                let ref = try await ProviderToolResultPage.retain(report, tool: "ability.save", root: root, owner: nil)
                summary["result_handle"] = .string(ref.handle)
                if changed > 0 { summary["differ"] = .int(Int64(changed)) }
            } catch { summary["detail"] = .string("I couldn't keep the comparison for rereading.") }
        }
        saved["comparison"] = .object(summary)
        return saved
    }

    static func showingComparison(_ receipt: JSONValue, turn: Turn) async -> JSONValue {
        guard !turn.untrustedSteering, case .object(var fields) = receipt else { return receipt }
        for key in ["result", "receipts", "repairs"] {
            if case .object? = fields[key], let body = fields[key], body.objectValue?["comparison"] != nil || body.objectValue?["repairs"] != nil {
                fields[key] = await showingComparison(body, turn: turn)
            } else if case .array(var rows)? = fields[key] {
                for index in rows.indices { rows[index] = await showingComparison(rows[index], turn: turn) }
                fields[key] = .array(rows)
            }
        }
        if var comparison = fields["comparison"]?.objectValue, comparison["differ"] != nil,
           let handle = comparison["result_handle"]?.stringValue,
           let cases = await ProviderToolResultRecoveryStore.shared.comparison(handle, turn: turn) {
            let differences = cases.lazy.filter { $0.objectValue?["change"] != .string("same") }.prefix(3)
            comparison["differ"] = .array(Array(differences))
            fields["comparison"] = .object(comparison)
        }
        return .object(fields)
    }
}

extension Parts.PastRun {
    struct Finding {
        let what: String
        var before: JSONValue?
        var after: JSONValue?
    }

    func name(defaultingTo id: String) -> String {
        let fields = input.objectValue ?? [:]
        let happening = fields["weigh"]?.objectValue?["happening"]?.objectValue
        let first = calls.first { $0.objectValue?["call"]?.arrayValue?.first != .string("bindings") }
        let reply = first?.objectValue?["out"]?.stringValue.flatMap { try? JSONValue.parse(Data($0.utf8)) }
        let result = reply?.objectValue?["value"]?.objectValue
        for item in [happening, fields, fields["message"]?.objectValue, fields["wake"]?.objectValue, result, returned.objectValue] {
            for key in ["title", "name", "from", "sender", "words", "subject", "about", "label"] {
                if let name = item?[key]?.nonemptyString { return String(name.prefix(72)) }
            }
        }
        return detail.kind == TurnWeigh.hourKind ? "chooseHour" : id + " #\(detail.seq)"
    }

    func finding(_ receipt: JSONValue, version: String) -> Finding? {
        guard let fields = receipt.objectValue else { return nil }
        let omitted = fields["omitted"]?.arrayValue ?? []
        if let stopped = fields["stopped"]?.objectValue, let asked = stopped["asked"] {
            let name = Self.operation(asked)
            let earlier = stopped["instead_of"]?.arrayValue
            if let earlier, earlier.prefix(2).elementsEqual((asked.arrayValue ?? []).prefix(2)),
               let old = Self.arguments(.array(earlier)), let new = Self.arguments(asked) {
                return Self.difference(old, new, what: "would now ask \(name) with different arguments")
            }
            return Finding(what: "would now ask \(name), with no recorded answer")
        }
        if fields["error"]?.objectValue?["origin"] == .string("javascript") { return Finding(what: "would throw") }
        guard fields["status"] == .string("ok"), let value = fields["returned"] else { return nil }
        let now: JSONValue
        switch detail.kind {
        case Attention.weighKind:
            guard case .worth(let worth, let said) = TurnWeigh.judgment(receipt, program: version) else {
                return Finding(what: "no valid worth")
            }
            now = said ?? .double(worth)
            guard let stated = (returned.objectValue?["worth"] ?? returned).numberValue(coercingStrings: false, finiteOnly: true) else { return nil }
            let before = max(0, stated)
            if before != worth {
                let change = before == 0 ? "would now notice" : worth == 0 ? "would now let pass" : "worth changed"
                return Finding(what: change, before: .double(before), after: .double(worth))
            }
        case TurnWeigh.hourKind:
            let cares = input.objectValue?["chooseHour"]?.arrayValue ?? []
            if value.objectValue?["care"] == .null {
                if returned == .null { return Finding(what: "same") }
                let was = cares.first { $0.objectValue?["id"] == returned }
                return Finding(what: "would leave the hour free", before: Self.excerpt(was?.objectValue?["about"] ?? returned))
            }
            guard let raw = value.objectValue?["care"]?.stringValue, let id = UUID(uuidString: raw),
                  let choice = cares.first(where: { $0.objectValue?["id"] == .string(id.uuidString) }) else {
                return Finding(what: "invalid hour choice")
            }
            if returned == .string(id.uuidString) { return Finding(what: "same") }
            if returned == .null { return Finding(what: "would take the hour", after: Self.excerpt(choice.objectValue?["about"] ?? .string(raw))) }
            let was = cares.first { $0.objectValue?["id"] == returned }
            return Finding(what: "would choose another care", before: Self.excerpt(was?.objectValue?["about"] ?? returned),
                after: Self.excerpt(choice.objectValue?["about"] ?? .string(raw)))
        default: now = value
        }
        let missing = omitted.prefix(3).map(Self.operation)
        let more = omitted.count > missing.count ? " and \(omitted.count - missing.count) more" : ""
        let change = missing.isEmpty ? "" : "would omit " + missing.joined(separator: ", ") + more
        if returned == now { return Finding(what: change.isEmpty ? "same" : change) }
        return Self.difference(returned, now, what: change.isEmpty ? "return changed" : change + " and return changed")
    }

    private static func operation(_ signature: JSONValue) -> String {
        guard let parts = signature.arrayValue, parts.count == 4 else { return "a new call" }
        let kind = parts[0].stringValue ?? "call"
        let id = parts[1].nonemptyString ?? kind
        if kind == "read", let page = arguments(signature)?.arrayValue?.first?.stringValue {
            return "read " + String(page.prefix(60))
        }
        let name = kind == "state" ? "host.state." + id : id
        return String(name.prefix(80))
    }

    private static func arguments(_ signature: JSONValue) -> JSONValue? {
        guard let parts = signature.arrayValue, parts.count == 4, let args = parts[2].stringValue else { return nil }
        return try? JSONValue.parse(Data(args.utf8))
    }

    private static func excerpt(_ value: JSONValue) -> JSONValue {
        guard let text = try? value.serialize(pretty: false), text.utf8.count > 160 else { return value }
        return .string(String(text.prefix(140)) + "…")
    }

    private static func difference(_ before: JSONValue, _ after: JSONValue, what: String) -> Finding {
        var path = "", old = before, new = after
        while path.utf8.count < 100 {
            if let left = old.objectValue, let right = new.objectValue,
               let key = Set(left.keys).union(right.keys).sorted().first(where: { left[$0] != right[$0] }) {
                path += "." + String(key.prefix(64))
                old = left[key] ?? .string("(absent)")
                new = right[key] ?? .string("(absent)")
            } else if let left = old.arrayValue, let right = new.arrayValue {
                let i = (0..<min(left.count, right.count)).first(where: { left[$0] != right[$0] }) ?? min(left.count, right.count)
                path += "[\(i)]"
                old = left.indices.contains(i) ? left[i] : .string("(absent)")
                new = right.indices.contains(i) ? right[i] : .string("(absent)")
            } else { break }
        }
        return Finding(what: what + (path.isEmpty ? "" : " at " + path), before: excerpt(old), after: excerpt(new))
    }
}
