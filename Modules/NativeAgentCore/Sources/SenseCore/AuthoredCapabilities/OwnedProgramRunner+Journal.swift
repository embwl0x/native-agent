import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OwnedProgramRunner+Journal.swift` | Ordered replay with unknown notebook effects, retained evidence, bounded receipt (an uncaught call that ran unconfirmed keeps its answer) and one-time journal retrieval |

extension OwnedProgramRunner {
    final class Journal {
        private let source: String
        private lazy var lines = OwnedProgram.Analysis.lines(host.shownScript(source))
        let preview: Bool
        var strict: Bool
        let part: Bool
        let programEntry: OwnedProgram.Entry
        let partVersion: String
        let replay: [JSONValue]
        let answer: JSONValue
        let recheckReads: Bool
        let host: any OwnedProgramHostProfile
        let execution: OwnedProgramExecution
        let actionsInFlight: ActionTasks
        var notebookRoot: URL
        let partID: String
        var ledger: [JSONValue] = []
        var ledgerBytes = 0
        var log: [String] = []
        var logBytes = 0
        var notebookChanged = false
        var notebookChangeKnown = true
        var notebookEffect: ToolFailureError.Effects = .none
        private var uncertainWriteEffects: ToolFailureError.Effects?
        var notebookListChange: JSONValue?
        private var lastNotebookWrites: [String: (at: Int, value: JSONValue?)] = [:]
        var stopped: [String: JSONValue]?
        var refusals: [Int: [String: JSONValue]] = [:]
        var unconfirmedAnswers: [Int: JSONValue] = [:]
        var nextResults: [Int: JSONValue] = [:]
        var refusedAfterStop = 0
        var unjournaled = false
        var returned: JSONValue = .null
        var observations: [JSONValue] = []
        var lastShape: (n: Int, shape: JSONValue)?
        var beyond: [String: JSONValue] = [:]
        var error: [String: JSONValue]?
        var timedOut = false
        var steps: [(label: String, guidance: String)] = []
        var expectFail: String?
        var expectFailSeen = false
        var expectFailMatched = false
        var expectFailOther: String?
        var stepTotal: Int?
        var decideData: JSONValue = .null
        var journal: [JSONValue] = []
        var replayed = 0
        var readContent: JSONValue = .null
        var readProjections: JSONValue = .array([])
        let replayContent = ReadContent()
        var newest: [String: String] = [:]
        var seen: Set<String> = []
        var stale: [String: JSONValue]?
        let ownWrites: [(at: Int, page: String, item: String?, version: String?)]
        var isCancelled: Bool { Task.isCancelled }
        var liveRun: Bool { !preview && !(host is OwnedProgramFixtures) }
        init(source: String, preview: Bool, program: OwnedProgram, replay: Replay?,
             host: any OwnedProgramHostProfile, execution: OwnedProgramExecution, actionsInFlight: ActionTasks, notebookRoot: URL, partID: String) {
            self.source = source
            self.preview = preview; self.strict = program.isStrict
            self.part = program.isPart
            self.programEntry = program.entry
            self.partVersion = program.version
            self.replay = replay?.journal ?? []; self.answer = replay?.answer ?? .null
            self.recheckReads = replay?.recheckReads ?? true
            self.execution = execution; self.host = host; self.actionsInFlight = actionsInFlight
            self.notebookRoot = notebookRoot; self.partID = partID
            var resolutionFailure: Error?
            var ownWrites: [(at: Int, page: String, item: String?, version: String?)] = []
            do { ownWrites = try (replay?.journal ?? []).enumerated().compactMap { at, entry in
                guard let target = try OwnedProgramRunner.target(entry, host: host), target.write, case .object(let fields) = entry,
                      case .object(let row)? = fields["row"] else { return nil }
                let wrote = if let effects = row["effects"]?.stringValue { ["occurred", "partial", "unknown"].contains(effects) }
                    else { ["ok", "unconfirmed"].contains(row["status"]?.scalarText ?? "") }
                guard wrote else { return nil }
                let out = fields["out"]?.scalarText.map(OwnedProgramRunner.readValue)
                let version: String? = if case .object(let value)? = out { value["page_version"]?.scalarText } else { nil }
                return (at, target.page, target.item, version)
            } } catch { resolutionFailure = error }
            self.ownWrites = ownWrites
            for (at, entry) in self.replay.enumerated() {
                guard let fields = entry.objectValue, let call = fields["call"]?.arrayValue, call.count == 4,
                      call[0] == .string("state"), let operation = call[1].stringValue, let args = call[2].stringValue,
                      let values = (try? JSONValue.parse(Data(args.utf8)))?.arrayValue,
                      let notebook = try? AbilityStore.NotebookCall(operation, values), let key = notebook.writeKey,
                      let out = fields["out"]?.stringValue else { continue }
                let effects = fields["notebook_effects"]?.stringValue ?? "unknown"
                if effects == "occurred" { notebookChanged = true }
                if effects == "unknown" { notebookChangeKnown = false }
                let reply = try? JSONValue.parse(Data(out.utf8))
                if reply?.objectValue?["ok"] == .bool(true) {
                    if let value = notebook.writtenValue(reply: reply?.objectValue?["value"]) {
                        lastNotebookWrites[key] = (at, value)
                    }
                } else if effects != "none" {
                    lastNotebookWrites[key] = (at, nil)
                }
            }
            if let resolutionFailure {
                stopped = ["reason": .string("action_catalog_unavailable"), "detail": .string(resolutionFailure.localizedDescription)]
            }
            for version in OwnedProgramRunner.ownVersions(replay?.journal ?? []) { own(version) }
        }
        func own(_ version: String) {
            newest[String(OwnedProgramRunner.versionScope(version).split(separator: "/").first ?? "")] = version
            seen.insert(version)
        }
        func complete(_ fields: [String: JSONValue]) {
            if stopped == nil, case .object(let report)? = fields["exception"], case .int(let n)? = report["n"],
               let refused = refusals[Int(n)] {
                stopped = refused
            }
            if case .object(var report)? = fields["exception"], stopped == nil {
                report["origin"] = .string("javascript")
                let message = report["message"]?.scalarText ?? "error"
                if report.removeValue(forKey: "syntax") == .bool(true) {
                    report["reason"] = .string("script_syntax")
                    report["rule"] = .string(programEntry == .functionBody ? "javascript_function_body" : "javascript_entry")
                    let instruction = part ? "Fix the reported syntax in \(partID) with ability.save."
                        : message.range(of: #"\bawait\b"#, options: .regularExpression) != nil
                        ? "Remove top-level await. app.* calls return synchronously."
                        : "Fix the reported JavaScript syntax at the indicated line."
                    report["instruction"] = .string(instruction)
                }
                if let name = message.range(of: #"(?<=Can't find variable: )\w+"#, options: .regularExpression).map({ String(message[$0]) }) {
                    do {
                    if let example = try host.actionIDs.first(where: { $0.hasPrefix(name + ".") }) {
                        report["reason"] = .string("script_name")
                        report["instruction"] = .string("""
                            Inside a script, actions live under app: use app.\(name).… (for example \
                            app.\(example)()).
                            """)
                    } else if name == "host" {
                        report["reason"] = .string("script_name")
                        report["instruction"] = .string("""
                            `host` exists only inside a saved ability (ability.save): an ad-hoc app script has app.* and nothing else. Use \
                            app.<page>.<action>() here, or save the code as an ability and run authored.<id>.
                            """)
                    }
                    } catch { report["catalog_error"] = .string(error.localizedDescription) }
                }
                report.removeValue(forKey: "name")
                if case .int(let line)? = report["line"], line > 0 { report["source"] = sourceLine(Int(line)) }
                if case .int(let n)? = report["n"], ledger.indices.contains(Int(n) - 1),
                   case .object(let row) = ledger[Int(n) - 1] {
                    report["call"] = row["call"] ?? .null
                    for key in ["try_instead", "remedy", "argument_path"] { report[key] = row[key] }
                }
                if case .int(let n)? = report["n"] {
                    if let kept = unconfirmedAnswers[Int(n)] { report["answer"] = kept }
                    if let read = nextResults[Int(n)] { report["next_result"] = read }
                }
                if report["reason"] == nil, report["n"] == nil, message.hasPrefix("TypeError") || message.contains("JSON Parse error") {
                    let root = message.range(of: #"(?<=evaluating ')[A-Za-z_$][A-Za-z0-9_$]*"#, options: .regularExpression)
                        .map { String(message[$0]) }
                    let read: (what: String, shape: JSONValue)? = root == "input"
                        ? execution.input.map { (what: "the invocation's input", shape: CallLedger.shape($0)) }
                        : lastShape.map { (what: "call \($0.n)'s result", shape: $0.shape) }
                    if let field = fields["holding"], root != "input" { report["holding"] = field }
                    else if let read { report["holding"] = .object(["read": .string(read.what), "shape": read.shape]) }
                }
                if part {
                    report["ability"] = .string(partID)
                    report["version"] = .string(partVersion)
                    report["cause"] = .string(message)
                    let place = report["line"]?.scalarText.map { " at line " + $0 } ?? " (source line unavailable)"
                    report["message"] = .string("Ability \(partID)\(place): \(message)")
                    if report["reason"] == nil { report["reason"] = .string("javascript_exception") }
                    if report["remedy"] == nil {
                        report["remedy"] = Repair.remedy(owner: "ability " + partID + place,
                            nextCall: .object(["tool": .string("app"), "input": .object([
                                "action": .string("ability.read"), "args": .object(["id": .string(partID)])])]), tap: nil,
                            instruction: "Read the named ability and repair its expression with ability.save; inspect reached effects before running it again.")
                    }
                }
                error = report
            }
            if stopped == nil, case .string(let detail)? = fields["unreadableReturn"] {
                if strict { stopped = ["reason": .string("unreadable_return"), "detail": .string(detail)] }
                else { error = ["reason": .string("unreadable_return"), "message": .string(detail),
                                "origin": .string("javascript")] }
            }
            returned = fields["returned"] ?? .null
            if !preview { beyond = fields.filter { ["more", "found"].contains($0.key) && $0.value.arrayValue?.isEmpty == false } }
            if stopped == nil, error == nil, !timedOut, replayed < replay.count {
                stopped = ["reason": .string("diverged"), "detail": .string(
                    "This resumed run returned after matching \(replayed) of \(replay.count) saved calls. "
                    + "It did not use your answer. Read the recorded effects before deciding what remains.")]
                returned = .null
            }
            if strict, stopped == nil, !timedOut, let code = expectFail {
                stopped = ["reason": .string("expected_failure_not_seen"),
                           "detail": .string("app.expect_fail(\"\(code)\") was never closed, so nothing failed as declared.")]
            }
        }
        func fail(_ failure: SenseFailure) {
            if failure.code != "cancelled", stopped?["reason"] == .string("cancelled") { stopped = nil }
            if failure.code == "timeout" {
                timedOut = true
                error = ["reason": .string(failure.code), "message": .string(failure.message)]
                error?["remedy"] = failure.remedy
            }
            else if failure.code == "cancelled" {
                stopped = ["reason": .string("cancelled"), "detail": .string("The turn was stopped, so the script was ended.")]
            } else if stopped == nil {
                error = ["reason": .string(failure.code), "message": .string(String(failure.message.prefix(400)))]
                error?["remedy"] = failure.remedy
                if part { error?["origin"] = .string("runtime") }
            }
        }
        func say(_ text: String) {
            guard logBytes < OwnedProgramRunner.logLimit else { return }
            let kept = String(text.prefix(OwnedProgramRunner.logLimit - logBytes))
            logBytes += kept.utf8.count; log.append(kept)
        }
        func sourceLine(_ line: Int) -> JSONValue {
            guard line >= 1, line <= lines.count else { return .null }
            return .string(String(lines[line - 1].trimmingCharacters(in: .whitespaces).prefix(160)))
        }
        func call(kind: String, id: String, args: Data, line: Int) async -> String {
            guard case .array(let given)? = try? JSONValue.parse(args) else {
                stopped = ["line": .int(Int64(line)), "reason": .string("invalid_args"),
                           "detail": .string("The helper call arguments are not a JSON array. Repair the helper protocol; no call ran.")]
                return encode(["ok": .bool(false), "reason": .string("invalid_args"),
                               "detail": stopped?["detail"] ?? .null, "stopped": .bool(true)], line: line, n: ledger.count + 1)
            }
            let kind = kind == "primitive" && host.primitiveAction(id) == nil ? "action" : kind
            let notebookCall: AbilityStore.NotebookCall?
            if kind == "state", stopped == nil {
                let n = ledger.count + 1
                do {
                    guard programEntry != .face else {
                        return encode(["ok": .bool(false), "reason": .string("projection_only"),
                            "detail": .string("A face reads only its frozen sources, never a notebook."), "stopped": .bool(true)], line: line, n: n)
                    }
                    guard host.allowsNotebook else {
                        return encode(["ok": .bool(false), "reason": .string("not_declared"),
                            "detail": .string("This run has no notebook access."), "stopped": .bool(true)], line: line, n: n)
                    }
                    let call = try AbilityStore.NotebookCall(id, given)
                    let value = try call.checkedWriteValue()
                    try await host.checkNotebook(value, keyedWrite: call.keyedWrite)
                    notebookCall = call
                } catch {
                    let code = (error as? SenseFailure)?.code ?? "bad_state"
                    return encode(["ok": .bool(false), "reason": .string(code), "detail": .string(error.localizedDescription),
                        "stopped": .bool(false)], line: line, n: n)
                }
            } else { notebookCall = nil }
            do {
            let live = programEntry == .functionBody && !strict && !preview && replay.isEmpty && stopped == nil
            if live, !part, kind == "read", given.count == 2, given[0].trimmedString?.lowercased() == "home",
               let name = given[1].nonblankString, !isCancelled, ledgerBytes < OwnedProgramRunner.ledgerLimit,
               let resolve = execution.homeRecord, let (reader, args) = try await resolve(name) {
                return await dispatch(kind: "action", id: reader.id, given: [args], line: line, binding: reader)
            }
            let binding: ScriptActionBinding? = if live, kind == "action", let script = host as? any ScriptActionHost {
                try script.bindScriptAction(id)
            } else { nil }
            let id = try binding?.id ?? (kind == "action" ? host.canonicalAction(id) : id)
            guard strict, ["action", "primitive", "read", "find", "decide", "state"].contains(kind), stopped == nil else {
                return await dispatch(kind: kind, id: id, given: given, line: line, notebookCall: notebookCall, binding: binding)
            }
            var evidence = try kind == "action" ? host.callArgumentsForEvidence(id, given: given) : given
            if case .cas(_, let expected, _, _)? = notebookCall {
                evidence[1] = .string(try expected.serializedSHA256())
            }
            let signature = JSONValue.array([.string(kind), .string(id),
                .string(try JSONValue.array(evidence).serialize(pretty: false)), .int(Int64(line))])
            guard replayed < replay.count else {
                let rows = ledger.count
                let out = await dispatch(kind: kind, id: id, given: given, line: line, notebookCall: notebookCall)
                var entry: [String: JSONValue] = ["call": signature, "out": .string(out),
                    "row": ledger.count > rows ? ledger[ledger.count - 1] : .null,
                    "read_content": readContent, "read_projections": readProjections]
                if notebookCall?.writes == true { entry["notebook_effects"] = .string(notebookEffect.rawValue) }
                entry["notebook_list_change"] = notebookListChange
                retain(entry)
                return deliver(out, kind: kind, id: id, given: given, row: ledger.last)
            }
            let n = ledger.count + 1
            guard case .object(let entry) = replay[replayed], sameCall(entry["call"], signature),
                  case .string(var out)? = entry["out"] else {
                let detail = "This resumed run took another path than the one that stopped, at call \(replayed + 1) of "
                    + "\(replay.count), so nothing more ran. Read the recorded effects before deciding what remains."
                stopped = ["line": .int(Int64(line)), "source": sourceLine(line), "reason": .string("diverged"),
                           "detail": .string(detail)]
                return encode(["ok": .bool(false), "reason": .string("diverged"), "detail": .string(detail),
                               "stopped": .bool(true)], line: line, n: n)
            }
            replayed += 1
            var row = CallLedger.replayed(entry["row"] ?? .null)
            let read: Bool
            if case .object(let fields) = row, let declared = fields["read_only"] {
                read = declared == .bool(true)
            } else if kind == "primitive" {
                let named: [String: JSONValue] = if case .object(let named)? = given.first { named } else { [:] }
                read = host.primitiveAction(id)?.readOnly(named) == true
            } else {
                read = try host.action(id)?.read == true
            }
            let reread = try recheckReads && Self.status(row) != "answered"
                && (kind == "read" || kind == "find" || (["action", "primitive"].contains(kind) && read))
                && (kind != "action" || host.action(id)?.advisory != true)
            func changed(_ name: String, was: JSONValue, now: JSONValue) -> String {
                let detail = "\(name) reads differently than when this run stopped, so nothing more ran: what it "
                    + "went on from has changed. Read the recorded effects before deciding what remains."
                stopped = ["line": .int(Int64(line)), "source": sourceLine(line), "call": .string(name),
                           "reason": .string("state_changed"), "detail": .string(detail), "was": was, "now": now]
                return encode(["ok": .bool(false), "reason": .string("state_changed"), "detail": .string(detail),
                               "stopped": .bool(true)], line: line, n: n)
            }
            if replayed == replay.count {
                out = encode(["ok": .bool(true), "value": answer], line: line, n: n)
                if case .object(var fields) = row {
                    for key in ["reason", "detail", "result", "result_bytes", "result_digest"] { fields.removeValue(forKey: key) }
                    fields["status"] = .string("answered")
                    row = .object(fields)
                }
            } else if recheckReads, let notebookCall, !notebookCall.writes {
                let now = await dispatch(kind: kind, id: id, given: given, line: line, notebookCall: notebookCall)
                let observed = (try? JSONValue.parse(Data(now.utf8)))?.objectValue?["value"]
                let saved = (try? JSONValue.parse(Data(out.utf8)))?.objectValue?["value"]
                let expected: JSONValue?
                if case .get(let key) = notebookCall, let later = lastNotebookWrites[key], later.at >= replayed {
                    expected = later.value
                } else if case .list(let prefix) = notebookCall {
                    expected = notebookListAfterWrites(saved, prefix: prefix)
                } else {
                    expected = saved
                }
                guard stopped == nil, observed != nil, expected == observed else {
                    return changed("ability notebook",
                        was: expected.flatMap { try? CallLedger.measured($0) }.map(JSONValue.object) ?? .null,
                        now: observed.flatMap { try? CallLedger.measured($0) }.map(JSONValue.object) ?? .null)
                }
            } else if reread, let mine = try writtenLater(.object(entry), at: replayed - 1) {
                let readVersion = OwnedProgramRunner.readValue(out).objectValue?["version"]?.stringValue
                let now: String? = if let readVersion, let left = mine.version,
                    OwnedProgramRunner.versionScope(readVersion) == OwnedProgramRunner.versionScope(left) {
                    await currentVersion(left)
                } else { nil }
                if mine.version == nil || now != mine.version {
                    return changed("read " + mine.page, was: mine.version.map(JSONValue.string) ?? .null, now: now.map(JSONValue.string) ?? .null)
                }
            } else if reread {
                let now = await dispatch(kind: kind, id: id, given: given, line: line)
                guard stopped == nil, let content = entry["read_content"], readContent == content,
                      content != .null || replayContent.normalize(OwnedProgramRunner.readValue(now))
                          == replayContent.normalize(OwnedProgramRunner.readValue(out)) else {
                    let name = kind == "action" ? id : ledger.last.flatMap { if case .object(let row) = $0 { row["call"]?.scalarText } else { nil } } ?? kind
                    return changed(name, was: OwnedProgramRunner.brief(out), now: OwnedProgramRunner.brief(now))
                }
                replayContent.include(entry["read_projections"] ?? .null)
                replayContent.include(readProjections)
                let row = ledger.last
                retain(["call": signature, "out": .string(now), "row": row ?? .null,
                        "read_content": readContent, "read_projections": readProjections])
                return deliver(now, kind: kind, id: id, given: given, row: row)
            }
            if case .object(let fields) = row {
                append(row)
                if (try? JSONValue.parse(Data(out.utf8)))?.objectValue?["ok"] == .bool(true) { _ = held(OwnedProgramRunner.readValue(out), n: n) }
                if expectFail != nil {
                    expectFailSeen = true
                    if fields["expected"] == .bool(true) { expectFailMatched = true }
                    else if fields["status"] == .string("failed") { expectFailOther = fields["reason"]?.scalarText }
                }
            }
            replayContent.include(entry["read_projections"] ?? .null)
            var recorded = entry
            recorded["call"] = signature
            recorded["out"] = .string(out)
            recorded["row"] = row
            recorded["form"] = nil
            retain(recorded)
            return deliver(out, kind: kind, id: id, given: given, row: row)
            } catch {
                let detail = """
                    The action catalog could not be read: \(error.localizedDescription). Repair its source before resuming; completed effects must not be \
                    repeated.
                    """
                stopped = ["line": .int(Int64(line)), "reason": .string("action_catalog_unavailable"), "detail": .string(detail)]
                return encode([
                    "ok": .bool(false), "reason": .string("action_catalog_unavailable"), "detail": .string(detail), "stopped": .bool(true)],
                    line: line,
                    n: ledger.count + 1
                )
            }
        }
        func sameCall(_ saved: JSONValue?, _ current: JSONValue) -> Bool {
            guard case .array(var was)? = saved, case .array(var now) = current,
                  was.count == 4, now.count == 4,
                  case .string(let oldArgs) = was[2], case .string(let newArgs) = now[2],
                  let oldValue = try? JSONValue.parse(Data(oldArgs.utf8)),
                  let newValue = try? JSONValue.parse(Data(newArgs.utf8)) else { return saved == current }
            was[2] = replayContent.normalize(oldValue)
            now[2] = replayContent.normalize(newValue)
            return was == now
        }
        func writtenLater(_ entry: JSONValue, at index: Int) throws -> (at: Int, page: String, item: String?, version: String?)? {
            guard let read = try OwnedProgramRunner.target(entry, host: host), !read.write else { return nil }
            return ownWrites.last { $0.at > index && $0.page == read.page
                && (read.item == nil || $0.item == nil || $0.item == read.item) }
        }
        func currentVersion(_ version: String) async -> String? {
            let scope = OwnedProgramRunner.versionScope(version)
            let parts = scope.split(separator: "/", maxSplits: 1).map { JSONValue.string(String($0)) }
            guard let page = parts.first else { return nil }
            var input: [String: JSONValue] = ["page": page, host.scriptKey: .bool(true)]
            if parts.count > 1 { input["item"] = parts[1] }
            if preview { input["preview"] = .bool(true) }
            guard case .object(let read) = await actionsInFlight.perform(input, host: host, execution: execution) else { return nil }
            guard let now = read["version"]?.scalarText else {
                return read["status"] == .string("failed") || read["status"] == .string("refused") || read["ok"] == .bool(false) ? "" : nil
            }
            return OwnedProgramRunner.versionScope(now) == scope ? now : nil
        }
        static func status(_ row: JSONValue) -> String {
            if case .object(let fields) = row { fields["status"]?.scalarText ?? "" } else { "" }
        }
        func held(_ value: JSONValue, n: Int) -> JSONValue {
            if execution.beginScriptRead == nil { lastShape = (n, CallLedger.shape(value)) }
            return value
        }
        func encode(_ fields: [String: JSONValue], line: Int, n: Int) -> String {
            var fields = fields
            if fields["ok"] == .bool(false) {
                let advice: JSONValue?
                if let receipt = fields["receipt"] { advice = receipt.objectValue?["try_instead"] }
                else { advice = fields["try_instead"] }
                fields["try_instead"] = advice ?? .null
            }
            fields["line"] = .int(Int64(line))
            fields["n"] = .int(Int64(n))
            return (try? JSONValue.object(fields).serialize(pretty: false)) ?? #"{"ok":false,"reason":"internal","detail":"unreadable","try_instead":null}"#
        }
        func append(_ row: JSONValue) {
            if strict, part, liveRun, let fields = row.objectValue, fields["read_only"] == .bool(false) {
                if fields["effects"] == .string("unknown") { uncertainWriteEffects = .unknown }
                if fields["effects"] == .string("partial"), uncertainWriteEffects == nil { uncertainWriteEffects = .partial }
            }
            guard !unjournaled else { return }
            account(row)
            ledger.append(row)
        }
        private func deliver(_ out: String, kind: String, id: String, given: [JSONValue], row: JSONValue?) -> String {
            guard var frame = (try? JSONValue.parse(Data(out.utf8)))?.objectValue,
                  decorate(&frame, kind: kind, id: id, given: given, row: row) else { return out }
            return (try? JSONValue.object(frame).serialize(pretty: false)) ?? out
        }
        @discardableResult
        func decorate(_ frame: inout [String: JSONValue], kind: String, id: String, given: [JSONValue], row: JSONValue?) -> Bool {
            guard ["action", "read", "find"].contains(kind), Self.status(row ?? .null) != "answered",
                  frame["ok"] == .bool(true), let value = frame["value"], value.objectValue != nil else { return false }
            if kind == "action", id == OwnedProgramRunner.pastCallsAction { frame["again"] = .bool(true) }
            let evidence = row?.objectValue ?? [:]
            let read = evidence["read_only"] == .bool(true) && (evidence["effects"] ?? .string("none")) == .string("none")
            let form: OwnedProgramAnswerForm?
            if kind == "action", let script = host as? any ScriptActionHost {
                form = script.actionAnswerForm(value, id: id, given: given, read: read, flatContinuation: evidence["next_call"])
            } else {
                let input: [String: JSONValue]
                if kind == "action" {
                    guard case .success(let bound) = host.doorInput(id: id, given: given) else { return frame["again"] != nil }
                    input = bound
                } else { input = Self.readInput(kind: kind, given: given) }
                form = host.answerForm(value, input: input, read: read, flatContinuation: evidence["next_call"])
            }
            guard let form else { return frame["again"] != nil }
            frame["form"] = form.frame
            if form.valueInResult { frame["form_value_in_result"] = .bool(true) }
            frame["more_action"] = form.continuation.map { .string($0.action) }
            return true
        }
        func retain(_ entry: [String: JSONValue]) {
            guard part else { return }
            let value = JSONValue.object(entry)
            account(value)
            journal.append(value)
        }
        private func account(_ value: JSONValue) {
            do { ledgerBytes += try value.serializedData(pretty: false).count }
            catch { unserializable(error) }
        }
        func unserializable(_ error: Error) {
            stopped = ["reason": .string("serialization_failed"),
                       "detail": .string("""
                           The produced receipt could not be serialized: \(error.localizedDescription). Its effects remain recorded; repair the \
                           receipt before continuing.
                           """)]
        }
        func record(_ receipt: JSONValue, into row: inout [String: JSONValue]) {
            guard case .object(let fields) = receipt else { return }
            for key in ["try_instead", "remedy", "argument_path", "irreversible", "did", "execution", "captured", "card_id",
                        "argument_form", "understood", "next_call", "undo"] { row[key] = fields[key] }
            if let came = fields["came"]?.stringValue, came != "done" {
                row["came"] = .string(came.hasPrefix("done") ? came : String(came.prefix { $0 != ":" }))
            }
            if let facts = host.receiptField("message_facts", in: receipt)?.objectValue,
               let exchange = facts["id"]?.stringValue, let word = facts["standing"]?.stringValue, fields["did"] != .string("looked") {
                row["message_facts"] = .object(["id": .string(exchange), "standing": .string(word)])
                if fields["did"] == .string("kept"), row["came"] == .string("not done") { row["execution"] = .string("held") }
            }
            if let read = fields["read_only"] { row["read_only"] = read }
            if let changed = fields["changed"] { row["changed"] = changed }
            if row["effects"] == nil, case .array(let children)? = fields["receipts"] {
                let said = children.compactMap { if case .object(let child) = $0 { OwnedProgramRunner.effects(child) } else { nil } }
                if let effects = ToolFailureError.Effects.merge(said) { row["effects"] = .string(effects.rawValue) }
            }
            if strict {
                let ids = OwnedProgramRunner.returnedIDs(receipt)
                if !ids.isEmpty { row["ids"] = .object(ids) }
            } else {
                var ids: [String: JSONValue] = [:]
                for key in OwnedProgramRunner.returnedNames {
                    guard let value = host.receiptField(key, in: receipt) else { continue }
                    switch value {
                    case .string(let id) where !id.isEmpty: ids[key] = value
                    case .int: ids[key] = value
                    default: break
                    }
                }
                if !ids.isEmpty { row["ids"] = .object(ids) }
            }
            if let given = fields["reason_given"] { row["reason_given"] = given }
            if row["call"] == .string("memory.recall"), host.receiptField("content_sha256", in: receipt) != nil,
               case .string(let content)? = host.receiptField("content", in: receipt), !content.isEmpty {
                row["exact_read"] = .object(["whole": .bool(host.receiptField("content_truncated", in: receipt) != .bool(true))])
            }
            for key in ["would_card", "approver", "would_hand_back"] where fields[key] != nil { row[key] = fields[key] }
            row["artifacts"] = CallLedger.artifacts(of: receipt)
            if let result = fields["action"] == nil ? receipt : fields["result"], case .object(let body) = result {
                let at = CallLedger.places(body)
                if fields["read_only"] != .bool(true), !at.isEmpty { row["at"] = .object(at) }
                row["images"] = CallLedger.images(body["images"])
            }
            if case .object(let effects)? = fields["side_effects"] {
                var seen: [String: JSONValue] = [:]
                if let raised = effects["notes_raised"], raised != .array([]) { seen["notes_raised"] = raised }
                if let knocks = effects["knocks_delivered"], knocks != .int(0) { seen["knocks_delivered"] = knocks }
                if !seen.isEmpty { row["side_effects"] = .object(seen) }
            }
        }
        func receipt() -> JSONValue {
            let said = CallLedger.texts(returned)
            let ledger = (self.ledger + replay.dropFirst(journal.count).compactMap { $0.objectValue?["row"].map(CallLedger.replayed) })
                .map { CallLedger.shown(CallLedger.published($0), naming: said) }
            var landed: [JSONValue] = [], changed: [JSONValue] = [], handed: [JSONValue] = []
            var unknown: [String] = [], unsure: [String] = []
            var card = false
            var effects = ToolFailureError.Effects.none
            for row in ledger {
                guard case .object(let fields) = row else { continue }
                card = card || fields["would_card"] == .bool(true)
                let reported = OwnedProgramRunner.reportedEffect(fields["effects"])
                if let reported { effects = effects.merging(reported) }
                guard let call = fields["call"]?.scalarText else { continue }
                let ok = fields["status"] == .string("ok")
                let took = reported == .some(.occurred) || reported == .some(.partial)
                if strict, ok || took, !call.hasPrefix("read "), !call.hasPrefix("find ") {
                    var item: [String: JSONValue] = ["n": fields["n"] ?? .null, "call": .string(call)]
                    if case .object(let ids)? = fields["ids"] { item.merge(ids) { own, _ in own } }
                    handed.append(.object(item))
                }
                guard case .int(let n)? = fields["n"], case .int(let line)? = fields["line"] else { continue }
                let label = "#\(n) line \(line) \(call)"
                if ok, fields["execution"] != .string("held") { landed.append(.string(label)) }
                if fields["effects"] != nil ? took : ok && fields["read_only"] == .bool(false) {
                    changed.append(.string(label))
                }
                if fields["status"] == .string("outcome_unknown"), fields["effects"] == nil { unknown.append(label) }
                if reported == .some(.unknown) { unsure.append(label) }
            }
            let withheld = preview && stopped == nil && !timedOut && error?["origin"] == .string("javascript")
                && ledger.contains { $0.objectValue?["status"] == .string("preview") }
            let status = stopped != nil ? "stopped" : timedOut ? "timed_out" : error != nil && !withheld ? "error" : "ok"
            let notebookTook = liveRun && notebookChanged
            let notebookUnknown = liveRun && !notebookChangeKnown
            let writeUncertainty: ToolFailureError.Effects? = notebookUnknown ? .unknown : uncertainWriteEffects
            let wantsContinuation = returned.objectValue?["again"].map { $0 != .null } == true
            let unconfirmedContinuation = status == "ok" && strict && part && liveRun && wantsContinuation && writeUncertainty != nil
            var out: [String: JSONValue] = [
                "status": .string(status),
                "execution": .string(preview ? "preview" : status == "ok" ? "executed" : "attempted"),
                "returned": returned,
                "calls": .array(ledger),
                "notebook_changed": notebookChangeKnown ? .bool(notebookChanged) : .null,
                "landed": .array(landed),
                "side_effects_not_observed": .string("Continuations a card wakes, and anything the app does after a call returns."),
            ]
            if preview {
                out["preview"] = .bool(true)
                out["would_card"] = card ? .bool(true) : withheld || status != "ok" ? .null : .bool(false)
                out["approver"] = card ? .string("owner") : .null
                out["preview_scope"] = .string("calls_reached")
            }
            if !observations.isEmpty { out["observations"] = .array(observations) }
            out.merge(beyond) { own, _ in own }
            if !log.isEmpty { out["log"] = .array(log.map(JSONValue.string)) }
            if var stopped {
                if refusedAfterStop > 0 { stopped["refused_after"] = .int(Int64(refusedAfterStop)) }
                out["stopped"] = .object(stopped)
                if let why = stopped["detail"]?.scalarText, !why.isEmpty { out["detail"] = .string(why) }
            }
            if timedOut, let detail = error?["message"]?.scalarText {
                out["detail"] = .string(detail + " Calls already recorded retain their reported effects.")
            }
            if withheld {
                out["preview_scope"] = .string("ended_at_first_write")
                out["detail"] = .string("The preview ends at its first write: the program needs that call's result to go on. Nothing was done.")
            } else if let error {
                out["error"] = .object(error)
                if part, error["origin"] == .string("javascript") { out["detail"] = error["message"] }
            }
            if notebookTook || !changed.isEmpty { effects = effects.merging(.occurred) }
            if let writeUncertainty { effects = effects.merging(writeUncertainty) }
            if !unknown.isEmpty { effects = effects.merging(.unknown) }
            out["effects"] = .string(effects.rawValue)
            if !changed.isEmpty { out["changed"] = .array(changed) }
            if strict, status == "stopped" { out["journal_ref"] = .string(OwnedProgramRunner.journals.keep(journal)) }
            if strict {
                out["steps"] = .array(steps.indices.map { i in
                    .object(["label": .string(steps[i].label), "status": .string(i == steps.count - 1 ? status : "ok")])
                })
            }
            if unconfirmedContinuation {
                out["handed_back"] = .string("The write's effects are unconfirmed. Check what changed before starting another invocation.")
                out["remedy"] = Repair.reconcile(
                    instruction: "Check what the write changed before starting another invocation. Preserve completed changes and do only what remains.",
                    nextCall: .object(["tool": .string("app"), "input": .object([
                        "action": .string("ability.read"), "args": .object(["id": .string(partID)])])]))
            }
            if status != "ok" {
                let stopReason = stopped.flatMap { $0["reason"]?.scalarText } ?? ""
                let code = stopReason.isEmpty ? error.flatMap { $0["reason"]?.scalarText } ?? "" : stopReason
                if !code.isEmpty { out["reason"] = .string(code) }
                let users = host.floorReasons.contains(stopReason) || stopReason == "needs_glass"
                let cardPreview = preview && code == "would_card"
                let cardInstruction = "Preview stopped at a call that would raise the user's approval card; no card was filed. "
                    + "Run the action outside preview when you want to request their approval."
                let asked = strict && stopReason == "decide"
                let ask = "It stopped to ask you hand_back.question: decide, then do only what is left."
                let at = stopped ?? error
                let n = at?["n"]?.scalarText
                let which = n.map { "Call \($0)" + (at?["call"]?.scalarText.map { " (\($0))" } ?? "") }
                    ?? "Line \(at?["line"]?.scalarText ?? "?")"
                let drop = "\(which) is the user's (\(stopReason)): drop that call and run the rest if you still want it."
                let check = (unknown + unsure).joined(separator: ", ")
                    + (unknown.isEmpty ? " ended with its effects unknown" : " got no answer") + ", so whether it took effect is unknown: "
                    + (at?["answer"] == nil ? "read the page to check" : "error.answer is what call \(n ?? "?") returned; check it")
                    + " before running it again, then do only what is left."
                let nothing = landed.isEmpty ? "Nothing landed. " : "Nothing changed. "
                let took = changed.isEmpty ? "" : "The calls in changed took effect; don't run them again. "
                let ended = ledger.isEmpty ? "" : "Nothing after call \(ledger.count) ran. "
                out["remedy"] = .object([
                    "kind": .string(users ? "drop_owners_line" : asked ? "decide"
                        : cardPreview ? "request_approval" : "read_ledger"),
                    "instruction": .string(changed.isEmpty && !notebookTook && !notebookUnknown
                        ? (!unknown.isEmpty || !unsure.isEmpty ? check
                            : users ? nothing + drop : asked ? nothing + ask
                            : cardPreview ? cardInstruction : nothing + ended + (at?["instruction"]?.scalarText
                                ?? "Fix what stopped it, then run it again."))
                        : took
                            + (!unknown.isEmpty || !unsure.isEmpty ? check : users ? drop : asked ? ask
                                : ended + "Inspect the recorded effects, then do only what is left.")),
                    "next_call": .null,
                ])
                if var recovery = at?["remedy"], recovery != .null {
                    if !users, !asked, !cardPreview, case .object(var fields) = recovery {
                        fields["instruction"] = .string(took + ended + (fields["instruction"]?.stringValue ?? ""))
                        recovery = .object(fields)
                    }
                    out["remedy"] = recovery
                }
                out["try_instead"] = at?["try_instead"]
                if timedOut, part, at?["remedy"] == nil || at?["remedy"] == .null {
                    out["remedy"] = Repair.reconcile(
                        instruction: """
                            Read ability \(partID) version \(partVersion) and its recorded effects. Revise the reported cause with ability.save, then keep \
                            the reviewed version; do not replay observed effects.
                            """,
                        nextCall: .object([
                            "tool": .string("app"),
                            "input": .object(["action": .string("ability.read"), "args": .object(["id": .string(partID)])])]))
                }
                if notebookUnknown || notebookTook, var remedy = out["remedy"]?.objectValue,
                   let instruction = remedy["instruction"]?.stringValue {
                    let evidence = notebookUnknown
                        ? "A notebook write has an unconfirmed result. Check the ability's notebook before repeating a write. "
                        : "The ability's notebook changed. Do not repeat its completed writes. "
                    remedy["instruction"] = .string(evidence + instruction)
                    out["remedy"] = .object(remedy)
                }
                if case .object(let holding)? = error?["holding"], let what = holding["read"]?.stringValue,
                   var remedy = out["remedy"]?.objectValue, let instruction = remedy["instruction"]?.stringValue {
                    remedy["instruction"] = .string(instruction + (holding["field"]?.stringValue.map { field in
                        " The code read \(field) of \(what), and that is \(holding["is"]?.stringValue ?? "missing")"
                            + (holding["on"]?.stringValue.map { " (\($0))" } ?? "")
                            + (holding["nearest"]?.stringValue.map { "; the nearest that is there is \($0)" } ?? "")
                            + (holding["fields"] == nil ? "." : "; error.holding.fields lists what is there.")
                    } ?? (" The failing line read \(what); holding.shape is its shape, where an empty "
                        + "list or an object read as a list shows. Check the line against it.")))
                    out["remedy"] = .object(remedy)
                }
                if strict {
                    var back: [String: JSONValue] = ["reason": .string(code.isEmpty ? status : code), "landed": .array(handed)]
                    if let step = steps.last {
                        let total = stepTotal.flatMap { $0 >= steps.count ? $0 : nil }
                        back["step"] = .string(total.map { "\(steps.count) of \($0)" } ?? "step \(steps.count)")
                        back["label"] = .string(step.label)
                        if !step.guidance.isEmpty { back["guidance"] = .string(step.guidance) }
                    }
                    if asked {
                        back["question"] = stopped?["detail"] ?? .null
                        if decideData != .null { back["data"] = decideData }
                    }
                    if code == "stale_version", let stale { back["difference"] = .object(stale) }
                    out["hand_back"] = .object(back)
                }
            }
            return .object(out)
        }
    }

    public static func journal(_ reference: JSONValue?) -> [JSONValue]? { journals.take(reference?.stringValue) }
    static let journals = Journals()
    final class Journals: Sendable {
        static let held = 16
        private let waiting = Mutex<[(id: String, journal: [JSONValue])]>([])
        func keep(_ journal: [JSONValue]) -> String {
            let id = "journal-" + UUID().uuidString.lowercased()
            waiting.withLock { waiting in
                waiting.append((id, journal))
                if waiting.count > Self.held { waiting.removeFirst(waiting.count - Self.held) }
            }
            return id
        }
        func take(_ id: String?) -> [JSONValue]? {
            guard let id else { return nil }
            return waiting.withLock { waiting in
                guard let at = waiting.firstIndex(where: { $0.id == id }) else { return nil }
                return waiting.remove(at: at).journal
            }
        }
    }
}
