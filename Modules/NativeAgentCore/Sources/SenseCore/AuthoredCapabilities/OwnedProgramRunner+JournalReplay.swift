import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OwnedProgramRunner+JournalReplay.swift` | Match saved calls, recheck reads against later writes and deliver the answer at the stop |

extension OwnedProgramRunner.Journal {
    func reconstructWrites() {
        var resolutionFailure: Error?
        do { ownWrites = try replay.enumerated().compactMap { at, entry in
            guard let target = try OwnedProgramRunner.target(entry, host: host), target.write, case .object(let fields) = entry,
                  case .object(let row)? = fields["row"] else { return nil }
            let wrote = if let effects = row["effects"]?.stringValue { ["occurred", "partial", "unknown"].contains(effects) }
                else { ["ok", "unconfirmed"].contains(row["status"]?.scalarText ?? "") }
            guard wrote else { return nil }
            let out = fields["out"]?.scalarText.map(OwnedProgramRunner.readValue)
            let version: String? = if case .object(let value)? = out { value["page_version"]?.scalarText } else { nil }
            return (at, target.page, target.item, version)
        } } catch { resolutionFailure = error }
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
        for version in OwnedProgramRunner.ownVersions(replay) { own(version) }
    }

    func replayCall(_ signature: JSONValue, kind: String, id: String, given: [JSONValue],
                    line: Int, notebookCall: AbilityStore.NotebookCall?) async throws -> String {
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
    }

    func sameCall(_ saved: JSONValue?, _ current: JSONValue, arguments: JSONValue? = nil) -> Bool {
        guard case .array(let was)? = saved, case .array(let now) = current, was.count == 4, now.count == 4,
              was[0] == now[0], was[1] == now[1], was[3] == now[3],
              case .string(let oldArgs) = was[2], case .string(let newArgs) = now[2],
              let oldValue = try? JSONValue.parse(Data(oldArgs.utf8)),
              let newValue = arguments ?? (try? JSONValue.parse(Data(newArgs.utf8))) else { return saved == current }
        return replayContent.normalize(oldValue) == replayContent.normalize(newValue)
    }
    private func writtenLater(_ entry: JSONValue, at index: Int) throws -> (at: Int, page: String, item: String?, version: String?)? {
        guard let read = try OwnedProgramRunner.target(entry, host: host), !read.write else { return nil }
        return ownWrites.last { $0.at > index && $0.page == read.page
            && (read.item == nil || $0.item == nil || $0.item == read.item) }
    }
    private func currentVersion(_ version: String) async -> String? {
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

    private func notebookListAfterWrites(_ saved: JSONValue?, prefix: String) -> JSONValue? {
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
}
