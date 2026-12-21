import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OwnedProgramRunner+JournalDispatch.swift` | Fresh call admission, execution and notebook effects |

extension OwnedProgramRunner.Journal {
    func dispatch(kind: String, id: String, given: [JSONValue], line: Int, notebookCall: AbilityStore.NotebookCall? = nil,
                  binding: ScriptActionBinding? = nil) async -> String {
        readContent = .null
        readProjections = .array([])
        notebookEffect = .none
        notebookListChange = nil
        unjournaled = !preview && kind == "primitive" && host.primitiveAction(id)?.journaled == false
        if part, ledgerBytes >= 4 * 1024 * 1024 {
            stopped = ["reason": .string("output_limit"), "detail": .string("The run's receipt ledger reached 4 MiB; no further call ran.")]
            return encode(["ok": .bool(false), "reason": .string("output_limit"),
                           "detail": stopped?["detail"] ?? .null, "stopped": .bool(true)], line: line, n: ledger.count + 1)
        }
        let n = ledger.count + 1
        var row: [String: JSONValue] = ["n": .int(Int64(n)), "line": .int(Int64(line))]
        if strict, !steps.isEmpty { row["step"] = .int(Int64(steps.count)) }
        let job = DispatchedCall(journal: self, kind: kind, id: id, line: line, n: n, given: given, row: row)
        if strict, kind == "expect_fail_end" { return closeExpectFail(job) }
        if let stopped {
            refusedAfterStop += 1
            let at = stopped["line"]?.scalarText ?? "?"
            return job.refuse("stopped", "The script stopped at line \(at); no app call runs after that.", stop: true)
        }
        let registeredAction: OwnedProgramAction?
        do {
            if let binding { registeredAction = binding.action }
            else { registeredAction = kind == "action" ? try host.action(id) : nil }
        } catch { return job.mark("action_catalog_unavailable", """
            The action catalog could not be read: \(error.localizedDescription). Repair its source before running this call.
            """) }
        if let notebookCall { return notebook(job, call: notebookCall) }
        if strict, ["step", "expect", "expect_fail", "decide"].contains(kind) { return await strictVerb(job) }
        if let refusal = admitCall(job) { return refusal }
        if let refusal = prepareInput(job, registeredAction: registeredAction, binding: binding) { return refusal }
        return await perform(job, registeredAction: registeredAction)
    }

    final class DispatchedCall {
        let journal: OwnedProgramRunner.Journal
        let kind: String
        let id: String
        let line: Int
        let n: Int
        let given: [JSONValue]
        let named: [String: JSONValue]
        var row: [String: JSONValue]
        var expected: String?
        var input: [String: JSONValue] = [:]
        var name = ""

        init(journal: OwnedProgramRunner.Journal, kind: String, id: String, line: Int, n: Int, given: [JSONValue], row: [String: JSONValue]) {
            self.journal = journal
            self.kind = kind
            self.id = id
            self.line = line
            self.n = n
            self.given = given
            let named: [String: JSONValue] = if case .object(let named)? = given.first { named } else { [:] }
            self.named = named
            self.row = row
        }

        func answer(_ fields: [String: JSONValue]) -> String {
            var frame = fields
            if !journal.strict { journal.decorate(&frame, kind: kind, id: id, given: given, row: journal.ledger.last) }
            return journal.encode(frame, line: line, n: n)
        }
        func refuse(_ reason: String, _ detail: String, stop: Bool) -> String {
            answer(["ok": .bool(false), "reason": .string(reason), "detail": .string(detail), "stopped": .bool(stop)])
        }
        func mark(_ reason: String, _ detail: String) -> String {
            journal.stopped = ["line": .int(Int64(line)), "source": journal.sourceLine(line), "reason": .string(reason), "detail": .string(detail)]
            return refuse(reason, detail, stop: true)
        }
        func halt(_ reason: String, _ detail: String, call name: String) -> String {
            row["call"] = .string(name)
            row["status"] = .string("not_run")
            row["reason"] = .string(reason)
            journal.append(.object(row))
            journal.stopped = ["n": .int(Int64(n)), "line": .int(Int64(line)), "source": journal.sourceLine(line), "call": .string(name),
                       "reason": .string(reason), "detail": .string(detail)]
            return refuse(reason, detail, stop: true)
        }
        func failed(_ reason: String) {
            guard expected != nil else { return }
            if reason == expected { row["expected"] = .bool(true); journal.expectFailMatched = true } else { journal.expectFailOther = reason }
        }
        func refused(_ reason: String, _ detail: String, call name: String, tryInstead: JSONValue? = nil) -> String {
            row["call"] = .string(name)
            row["status"] = .string("failed")
            row["reason"] = .string(reason)
            row["detail"] = .string(detail)
            row["effects"] = .string("none")
            row["try_instead"] = tryInstead
            failed(reason)
            journal.append(.object(row))
            var reply: [String: JSONValue] = ["ok": .bool(false), "reason": .string(reason), "detail": .string(detail),
                "stopped": .bool(false), "effects": .string("none"), "call": .string(name)]
            reply["try_instead"] = tryInstead
            return answer(reply)
        }
        func stopCall(_ reason: String, _ detail: String, call name: String, receipt: JSONValue?) -> String {
            journal.stopped = ["n": .int(Int64(n)), "line": .int(Int64(line)), "source": journal.sourceLine(line), "call": .string(name),
                       "reason": .string(reason), "detail": .string(detail)]
            if case .object(let fields)? = receipt {
                for key in ["try_instead", "remedy", "argument_path"] { journal.stopped?[key] = fields[key] }
            }
            var fields: [String: JSONValue] = ["ok": .bool(false), "reason": .string(reason), "detail": .string(detail),
                                               "stopped": .bool(true), "call": .string(name), "effects": row["effects"] ?? .string("none")]
            if let receipt { fields["receipt"] = receipt }
            return answer(fields)
        }
        func unexpected(_ code: String, _ receipt: JSONValue) -> String {
            stopCall("expected_failure_succeeded", "This call was declared to fail with \(code) (app.expect_fail), "
                + "but it answered without failing; the run stopped.", call: row["call"]?.scalarText ?? kind, receipt: receipt)
        }
    }

    private func closeExpectFail(_ job: DispatchedCall) -> String {
        let given = job.given
        defer { expectFail = nil }
        guard stopped == nil, let code = expectFail else { return job.answer(["ok": .bool(true), "value": .null]) }
        if given.first == .bool(true) {
            return job.mark("expect_fail_async", "app.expect_fail(\"\(code)\") was given an async function; it takes one plain call.")
        }
        guard expectFailMatched else {
            return job.mark("expected_failure_not_seen", "app.expect_fail(\"\(code)\") saw no call fail with \(code)"
                + (expectFailOther.map { "; it failed with \($0)." } ?? "."))
        }
        return job.answer(["ok": .bool(true), "value": .null])
    }

    func notebookListAfterWrites(_ saved: JSONValue?, prefix: String) -> JSONValue? {
        guard var listing = saved?.objectValue, let rows = listing["keys"]?.arrayValue,
              case .int(var bytes)? = listing["total_bytes"] else { return nil }
        var keys: [String: JSONValue] = [:]
        for row in rows {
            guard let key = row.objectValue?["key"]?.stringValue else { return nil }
            keys[key] = row
        }
        for entry in replay.dropFirst(replayed) {
            let fields = entry.objectValue
            guard let effects = fields?["notebook_effects"], effects != .string("none") else { continue }
            guard effects == .string("occurred"), let change = fields?["notebook_list_change"]?.objectValue,
                  let key = change["key"]?.stringValue, let before = change["before"], let after = change["after"],
                  case .int(let delta)? = change["bytes"] else { return nil }
            let (total, overflow) = bytes.addingReportingOverflow(delta)
            guard !overflow else { return nil }
            bytes = total
            if key.hasPrefix(prefix) {
                guard (keys[key] ?? .null) == before else { return nil }
                keys[key] = after == .null ? nil : after
            }
        }
        listing["keys"] = .array(keys.keys.sorted().compactMap { keys[$0] })
        listing["total_bytes"] = .int(bytes)
        return .object(listing)
    }

    private func notebook(_ job: DispatchedCall, call: AbilityStore.NotebookCall) -> String {
        do {
            let listChange: ((JSONValue) -> Void)? = if strict, liveRun {
                { self.notebookListChange = $0 }
            } else { nil }
            let value = try AbilityStore.notebook(dataRoot: notebookRoot, id: partID, call: call,
                expectedVersion: liveRun && call.writes ? partVersion : nil,
                writing: { self.notebookChanged = true; self.notebookEffect = .occurred },
                writeUncertain: { self.notebookChangeKnown = false; self.notebookEffect = .unknown },
                listChange: listChange)
            return job.answer(["ok": .bool(true), "value": held(value, n: job.n)])
        } catch {
            return job.answer(["ok": .bool(false), "reason": .string((error as? SenseFailure)?.code ?? "bad_state"),
                "detail": .string(error.localizedDescription), "stopped": .bool(false), "effects": .string(notebookEffect.rawValue)])
        }
    }

    private func strictVerb(_ job: DispatchedCall) async -> String {
        let kind = job.kind, given = job.given
        func text(_ i: Int) -> String { given.indices.contains(i) ? given[i].scalarText ?? "" : "" }
        switch kind {
        case "step":
            guard steps.count < OwnedProgramRunner.stepLimit else {
                return job.mark("step_limit", "A run declares at most \(OwnedProgramRunner.stepLimit) steps.")
            }
            steps.append((String(text(0).prefix(160)), String(text(1).prefix(400))))
            if given.count > 2, case .object(let options) = given[2], case .int(let of)? = options["of"], of > 0 {
                stepTotal = Int(of)
            }
        case "expect" where given.first != .bool(true):
            return job.mark("expect_failed", "Expected: \(text(1).prefix(400)). It was not so.")
        case "expect_fail":
            guard expectFail == nil else {
                return job.mark("expect_fail_nested", "app.expect_fail can't be nested; each one wraps one call.")
            }
            expectFail = text(0); expectFailSeen = false; expectFailMatched = false; expectFailOther = nil
        case "decide":
            let data = given.count > 1 ? given[1] : .null
            do {
                if let value = try await host.decide(text(0), data: data, execution: execution) {
                    job.row["call"] = .string("app.decide")
                    job.row["status"] = .string("answered")
                    job.row["effects"] = .string("none")
                    append(.object(job.row))
                    return job.answer(["ok": .bool(true), "value": held(value, n: job.n)])
                }
            } catch { return job.mark("fixture_mismatch", error.localizedDescription) }
            let bytes = (try? data.serialize(pretty: false)) ?? ""
            decideData = bytes.utf8.count <= OwnedProgramRunner.logLimit ? data : .string(String(bytes.prefix(OwnedProgramRunner.logLimit)))
            return job.mark("decide", String(text(0).prefix(400)))
        default: break
        }
        return job.answer(["ok": .bool(true), "value": .null])
    }

    private func admitCall(_ job: DispatchedCall) -> String? {
        let kind = job.kind, id = job.id
        if expectFail != nil, expectFailSeen {
            return job.halt("expect_fail_one_call", "app.expect_fail wraps one app call; this second one did not run.",
                        call: kind == "action" ? id : kind)
        }
        let expected = expectFail
        job.expected = expected
        if expected != nil { expectFailSeen = true }
        if isCancelled {
            return job.halt("cancelled", "The turn was stopped, so no app call runs from here.", call: kind == "action" ? id : kind)
        }
        return nil
    }

    private func prepareInput(_ job: DispatchedCall, registeredAction: OwnedProgramAction?, binding: ScriptActionBinding?) -> String? {
        let kind = job.kind, id = job.id, given = job.given
        var input: [String: JSONValue]
        let name: String
        switch kind {
        case "primitive":
            name = id
            guard given.count <= 1 else {
                return job.refused("invalid_args", "\(id) takes one named-argument object; nothing ran.", call: name)
            }
            guard part || actions < OwnedProgramRunner.actionLimit else {
                return job.halt("action_limit", "A script does at most \(OwnedProgramRunner.actionLimit) actions.", call: name)
            }
            actions += 1
            input = [:]
        case "action":
            name = id
            guard part || actions < OwnedProgramRunner.actionLimit else {
                return job.halt("action_limit", "A script does at most \(OwnedProgramRunner.actionLimit) actions.", call: name)
            }
            switch binding?.input(given) ?? host.doorInput(id: id, given: given) {
            case .success(let built):
                input = built
                if !host.scriptKey.isEmpty { input[host.scriptKey] = .bool(true) }
            case .failure(let problem): return job.refused(problem.reason, problem.detail, call: name, tryInstead: problem.tryInstead)
            }
            let callArgs: [String: JSONValue] = if case .object(let args)? = input["args"] { args } else { [:] }
            if strict, let action = registeredAction, action.versioned, !action.readOnly(callArgs) {
                if case .string(let given)? = input["expected_version"], !given.isEmpty {
                    guard seen.contains(given) else {
                        return job.refused("not_own_version", """
                            \(id) passed a version this run never read; an ability's write goes on its own read's version. It was not run.
                            """, call: name)
                    }
                } else if let version = newest[action.page] { input["expected_version"] = .string(version) }
            }
            actions += 1
        default:
            job.row["read_only"] = .bool(true)
            job.row["effects"] = .string("none")
            let words = given.compactMap(\.scalarText)
            name = kind == "find" ? "find " + (words.first ?? "") : "read " + words.joined(separator: "/")
            if kind == "read", given.count > 2 {
                job.row["argument_path"] = .string("app.read.arguments[2]")
                return job.refused("invalid_args", "app.read takes page and optional item, not extra arguments. Use app.<action>({args}) "
                    + "to select a target. Nothing was read.", call: name)
            }
            guard part || reads < OwnedProgramRunner.readLimit else {
                return job.halt("read_limit", "A script does at most \(OwnedProgramRunner.readLimit) reads.", call: name)
            }
            reads += 1
            input = Self.readInput(kind: kind, given: given)
            input[host.scriptKey] = .bool(true)
            if host.opensHomeItem(input) {
                return job.refused("action_required", "A script never opens a home item, since one can send or change something; "
                    + "this name was not looked up, so it may not exist. Read home with app.read(\"home\") to see its items and open one yourself.",
                    call: name)
            }
        }
        if preview, kind != "primitive" { input["preview"] = .bool(true) }
        job.input = input
        job.name = name
        return nil
    }

    static func readInput(kind: String, given: [JSONValue]) -> [String: JSONValue] {
        if kind == "find" { return ["find": given.first ?? .null] }
        var input = ["page": given.first ?? .null]
        if given.count > 1, given[1] != .null { input["item"] = given[1] }
        return input
    }

    private func callScopeForRead(_ input: [String: JSONValue]) -> OwnedProgramExecution.RecordRead? {
        guard !preview, input["preview"] != .bool(true), let turn = execution.turn else { return nil }
        return execution.beginScriptRead?(turn)
    }

    private func perform(_ job: DispatchedCall, registeredAction: OwnedProgramAction?) async -> String {
        let kind = job.kind, id = job.id, line = job.line, n = job.n, given = job.given, named = job.named
        let input = job.input, name = job.name, expected = job.expected
        job.row["call"] = .string(name)
        let arguments = if case .object(let args)? = input["args"] { args } else { named }
        let write = kind == "primitive" ? host.primitiveAction(id)?.readOnly(named) != true
            : kind == "action" && registeredAction?.readOnly(arguments) != true
        job.row["read_only"] = .bool(!write)
        let observe = callScopeForRead(input)
        let readContent = OwnedProgramRunner.ReadContent()
        var callExecution = execution
        callExecution.readContent = readContent
        let receipt: JSONValue
        if kind == "primitive", preview, write, id != PartOpenURLRequest.operation, host.primitiveAction(id)?.program != true {
            receipt = .object(["status": .string("preview"), "execution": .string("preview"), "effects": .string("none"), "result": .null])
        } else if kind == "primitive" {
            receipt = await actionsInFlight.primitive(id, arguments: given.first ?? .null, preview: preview, host: host, execution: callExecution)
        } else {
            receipt = await actionsInFlight.perform(input, host: host, execution: callExecution)
        }
        let envelope: JSONValue = if kind == "primitive", case .object(let fields) = receipt {
            .object(fields.filter { $0.key != "result" })
        } else { receipt }
        if case .object(let fields) = envelope, let effects = OwnedProgramRunner.effects(fields) {
            job.row["effects"] = .string(effects.rawValue)
        }
        var readIdentityFailure: String?
        if strict, !write {
            do {
                self.readContent = .string(try readContent.digest(receipt))
                readProjections = readContent.projections
            } catch {
                let detail = """
                    The call returned data that cannot have a JSON identity: \(error.localizedDescription). Its returned effects are retained; repair \
                    the producing action before resuming.
                    """
                readIdentityFailure = detail
                stopped = ["line": .int(Int64(line)), "reason": .string("read_identity_unavailable"), "detail": .string(detail)]
            }
        }
        let receipted = if case .object(let fields) = receipt {
            fields["status"]?.scalarText != nil
                && ToolFailureError.Effects(rawValue: JSONValue.trimmedScalarTextOrEmpty(fields["effects"])) != nil
                && (!host.evidence(envelope).successful || fields["result"] != nil)
        } else { false }
        let (outcome, reason, detail): (OwnedProgramRunner.Outcome, String, String)
        if let readIdentityFailure {
            (outcome, reason, detail) = (.unclear, "read_identity_unavailable", readIdentityFailure)
        } else if kind == "primitive", !receipted {
            (outcome, reason, detail) = (.unclear, "not_a_receipt", "The primitive returned no terminal status, effects or result.")
        } else {
            (outcome, reason, detail) = OwnedProgramRunner.classify(envelope, strict: strict || kind == "primitive", write: write, host: host)
        }
        func hand(_ receipt: JSONValue) -> JSONValue {
            guard kind == "action" || kind == "primitive", case .object(var fields) = host.answer(receipt) else { return receipt }
            if kind == "primitive" { return fields["result"] ?? .null }
            fields["call"] = .string(name)
            fields["effects"] = job.row["effects"] ?? .string(write ? "occurred" : "none")
            return .object(fields)
        }
        do { job.row.merge(try CallLedger.measured(receipt)) { _, new in new } }
        catch {
            job.row["result_bytes"] = .null
            if part { unserializable(error) }
        }
        if kind == "action" || kind == "primitive" { record(receipt, envelope: envelope, into: &job.row) } else if case .object(let read) = receipt {
            if let version = read["version"] { job.row["version"] = version }
            if let execution = read["execution"] { job.row["execution"] = execution }
        }
        if preview, kind == "primitive", let turn = callExecution.turn, case .object(let fields) = envelope {
            if job.row["execution"] == nil, outcome == .ok {
                job.row["execution"] = .string(host.primitiveAction(id)?.program == true ? "preview" : "executed")
            }
            if !write, let execution = job.row["execution"]?.stringValue {
                await TurnTracePersistLane(dataRootOverride: turn.dataRoot).previewRead(id, execution: execution,
                    status: fields["status"], surface: callExecution.surface, turn: turn)
            }
        }
        if strict, case .object(let fields) = receipt {
            if kind == "read", case .string(let version)? = fields["version"] { own(version) }
            if kind == "action", host.evidence(receipt).successful, case .string(let version)? = fields["page_version"] { own(version) }
            if kind == "action", fields["reason"]?.scalarText == "stale_version", let was = input["expected_version"]?.scalarText {
                stale = ["target": .string(OwnedProgramRunner.versionScope(was)), "was": .string(was), "now": fields["current_version"] ?? .null]
            }
        }
        if isCancelled || actionsInFlight.isCancelled {
            stopped = ["n": .int(Int64(n)), "line": .int(Int64(line)), "source": sourceLine(line),
                "call": .string(name), "reason": .string("cancelled"),
                "detail": .string("The turn was stopped; this call's actual result was kept.")]
        }
        switch outcome {
        case .ok, .preview:
            job.row["status"] = .string(job.row["captured"] == .bool(true) ? "captured" : outcome == .ok ? "ok" : "preview")
            let value = hand(receipt)
            if outcome == .ok, job.row["read_only"] == .bool(true), (job.row["effects"] ?? .string("none")) == .string("none"),
               var note = observe?(input, receipt, value) {
                note["n"] = .int(Int64(n))
                observations.append(.object(note))
                if note["held"] != nil { job.row["execution"] = .string("held") }
            }
            append(.object(job.row))
            if outcome == .ok, let code = expected { return job.unexpected(code, receipt) }
            return job.answer(["ok": .bool(true), "value": held(value, n: n)])
        case .failed:
            job.row["status"] = .string("failed")
            job.row["reason"] = .string(reason)
            if !detail.isEmpty { job.row["detail"] = .string(detail) }
            if strict, case .object(let fields) = envelope {
                let effects = OwnedProgramRunner.effects(fields) ?? (fields["status"] == .string("preview") ? ToolFailureError.Effects.none : nil)
                if let effects { job.row["effects"] = .string(effects.rawValue) }
            }
            job.failed(reason)
            append(.object(job.row))
            return job.answer(["ok": .bool(false), "reason": .string(reason), "detail": .string(detail.isEmpty ? reason : detail),
                           "stopped": .bool(false), "receipt": receipt, "effects": job.row["effects"] ?? .string("unknown"),
                           "call": .string(name)])
        case .unclear, .unconfirmed:
            job.row["status"] = .string("unconfirmed")
            job.row["reason"] = .string(reason)
            job.row["detail"] = .string(detail)
            if write, job.row["effects"] == nil { job.row["effects"] = .string("unknown") }
            append(.object(job.row))
            if let readIdentityFailure {
                return job.answer(["ok": .bool(false), "reason": .string("read_identity_unavailable"),
                    "detail": .string(readIdentityFailure), "stopped": .bool(true),
                    "receipt": receipt, "effects": job.row["effects"] ?? .string("unknown"), "call": .string(name)])
            }
            if let code = expected { return job.unexpected(code, receipt) }
            if outcome == .unconfirmed {
                var reply: [String: JSONValue] = ["ok": .bool(false), "reason": .string(reason), "detail": .string(detail),
                    "stopped": .bool(false), "receipt": receipt, "effects": job.row["effects"] ?? .string("unknown"), "call": .string(name)]
                if ["executed", "attempted"].contains(job.row["execution"]?.stringValue ?? ""),
                   case .int(let bytes)? = job.row["result_bytes"], bytes <= 4_194_304 {
                    let answer = hand(receipt)
                    reply["answer"] = answer
                    unconfirmedAnswers[n] = answer
                }
                return job.answer(reply)
            }
            return job.answer(["ok": .bool(true), "value": held(hand(receipt), n: n)])
        case .stop:
            let previewed = if case .object(let fields) = receipt { fields["status"] == .string("preview") } else { false }
            job.row["status"] = .string(reason == "cancelled" ? "not_run" : previewed ? "preview" : "refused")
            job.row["reason"] = .string(reason)
            if !detail.isEmpty { job.row["detail"] = .string(detail) }
            append(.object(job.row))
            var stop: [String: JSONValue] = ["n": .int(Int64(n)), "line": .int(Int64(line)), "source": sourceLine(line), "call": .string(name),
                                             "reason": .string(reason), "detail": .string(detail)]
            if case .object(let fields) = receipt {
                for key in ["approvalId", "not_run_status", "remedy"] { stop[key] = fields[key] }
            }
            let said = receipt.objectValue ?? [:]
            let held = host.evidence(receipt).waiting || host.evidence(said["result"] ?? .null).waiting
                || said["status"] == .string("needs_glass")
            let catchable = !strict && !preview && !previewed && !held && stopped == nil && reason != "cancelled"
            if catchable { refusals[n] = stop } else { stopped = stop }
            return job.answer(["ok": .bool(false), "reason": .string(reason), "detail": .string(detail.isEmpty ? reason : detail),
                           "stopped": .bool(!catchable), "receipt": receipt, "call": .string(name), "effects": job.row["effects"] ?? .string("none")])
        }
    }
}
