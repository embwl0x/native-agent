import DeskCore
import Foundation
import MacNerves
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `LiveFaces+Read.swift` | A live face's declared reads (`{action, args?, on?, every?}`, at most 8, every at least 5 seconds; a `turn.plan` cause in a saved read is let go, since no turn has a plan) and each read's answer as the face reads it (`{value, at, age, stale}`, `value` what an ability's run returned without its run receipt, and any other action's answer without the door's receipt, incomplete answers marked `partial` for display only, a change in value, coverage, drawing, error or error code reaching the view, `{error, at, age, stale}`, or a failed re-read's `error` beside the last good `value` and `at`, stale; a stale answer also says `confirmed`, the last time a read gave it; `past` holds its good answers as they changed, `[{at, age, value}]`, every answer merged into it by one bounded merge, at most 120 within the last hour and 256 KB, kept while the face is held, filtered by age when it draws and given only the room the face input has left after the current answers and controls) |

extension LiveFaces {
    struct Read: Sendable, Equatable {
        static let most = 8
        static let floor = 5.0
        static let filePrefix = "file.changed:"
        static let heard: Set<String> = Set(["turn.ended", "app.installed", "message.arrived:slack", "message.arrived:telegram",
            "person.here", "person.away", "network.up", "network.down", "chrome.tab_taken", "table.changed", "make.changed",
            "body.changed", TurnRecord.stepSignal] + AbilityStore.bodyJointSignals)

        let action: String
        let args: [String: JSONValue]
        let on: [String]
        let every: Double?

        var caused: Bool { !on.isEmpty || every != nil }
        var signals: [String] { on.filter { !$0.hasPrefix(Self.filePrefix) } }
        var files: [String] { on.filter { $0.hasPrefix(Self.filePrefix) }.map { String($0.dropFirst(Self.filePrefix.count)) } }
        var call: PartFace.Call { PartFace.Call(action, args.mapValues(PartFace.Value.init)) }

        func hears(_ signal: String) -> Bool {
            on.contains(signal) || (on.contains("body.changed") && signal.hasPrefix("body.changed:"))
        }

        var json: JSONValue {
            var fields: [String: JSONValue] = ["action": .string(action)]
            if !args.isEmpty { fields["args"] = .object(args) }
            if !on.isEmpty { fields["on"] = .array(on.map(JSONValue.string)) }
            if let every { fields["every"] = .double(every) }
            return .object(fields)
        }

        var said: String {
            let named = args.isEmpty ? action : action + " " + ((try? JSONValue.object(args).serialize(pretty: false)) ?? "")
            let causes = (every.map { ["every \(Self.seconds($0)) seconds"] } ?? []) + on.map { "on " + $0 }
            return named + (causes.isEmpty ? ", read once" : ", " + causes.joined(separator: " and "))
        }

        static func seconds(_ value: Double) -> String {
            Int64(exactly: value).map(String.init) ?? String(value)
        }

        static func json(_ reads: [String: Read]) -> JSONValue { .object(reads.mapValues(\.json)) }

        static func declaration(_ value: JSONValue, watching: Bool = false) throws -> [String: Read] {
            func bad(_ words: String) -> PartCallError { PartCallError(code: "bad_reads", message: words) }
            guard case .object(let named) = value else {
                throw bad("reads maps each name to {action, args?, on?, every?}: a read-only door action and what reads it again.")
            }
            guard named.count <= most else { throw bad("A face declares at most \(most) reads; this one declares \(named.count).") }
            var reads: [String: Read] = [:]
            for (name, entry) in named {
                guard !name.trimmingCharacters(in: .whitespaces).isEmpty, name.count <= 64, !name.contains(where: \.isNewline) else {
                    throw bad("A read's name is one short line, such as weather.")
                }
                guard case .object(let fields) = entry else { throw bad("\(name) is {action, args?, on?, every?}.") }
                let stray = Set(fields.keys).subtracting(["action", "args", "on", "every"]).sorted()
                guard stray.isEmpty else {
                    throw bad("\(name) holds " + stray.joined(separator: ", ") + ", which no read has; a read is {action, args?, on?, every?}.")
                }
                guard let action = fields["action"]?.stringValue?.trimmingCharacters(in: .whitespaces), !action.isEmpty else {
                    throw bad("\(name) names its action: a read-only door action, such as files.info.")
                }
                let args: [String: JSONValue]
                switch fields["args"] {
                case nil, .null?: args = [:]
                case .object(let given)?: args = given
                default: throw bad("\(name)'s args is an object, the action's own arguments.")
                }
                var on: [String] = []
                if let given = fields["on"] {
                    guard case .array(let list) = given else { throw bad("\(name)'s on is a list of signal names.") }
                    for item in list {
                        guard let signal = item.stringValue else { throw bad("\(name)'s on is a list of signal names.") }
                        if watching {
                            guard case .signal(let pattern)? = MyQueue.When("on " + signal) else {
                                throw bad("\(name) needs a watch signal, such as source.changed:calendar.")
                            }
                            on.append(pattern)
                            continue
                        }
                        if signal == "turn.plan" { continue }
                        let file = signal.hasPrefix(filePrefix) && !signal.dropFirst(filePrefix.count).trimmingCharacters(in: .whitespaces).isEmpty
                        guard file || heard.contains(signal) else {
                            throw bad("\(name) listens for \(signal), which a face does not hear. It hears " + heard.sorted().joined(separator: ", ")
                                + " and file.changed:<path>; a source with no event takes every.")
                        }
                        on.append(signal)
                    }
                }
                var every: Double?
                if let given = fields["every"] {
                    guard let seconds = given.finiteDoubleValue else { throw bad("\(name)'s every is a number of seconds.") }
                    guard seconds >= floor else {
                        throw PartCallError(code: "every_too_short", message: "\(name) asks every \(Self.seconds(seconds)) seconds; "
                            + "a read repeats at most every \(Self.seconds(floor)) seconds.")
                    }
                    guard seconds <= 86_400 else { throw bad("\(name)'s every is at most a day (86400 seconds).") }
                    every = seconds
                }
                reads[name] = Read(action: action, args: args, on: on, every: every)
            }
            return reads
        }
    }

    struct Outcome: Sendable {
        static let staleAfter = 2.5
        static let pastMost = 120
        static let pastSpan: TimeInterval = 3600
        static let pastBytes = 256 * 1024
        static let inputBytes = 4 * 1024 * 1024 - 64 * 1024
        static let sampleFrame = 64

        struct Sample: Sendable {
            let at: Date
            let value: JSONValue
            let bytes: Int
        }

        var value: JSONValue?
        let complete: Bool
        let error: String?
        let code: String?
        var drawn: Drawn?
        let at: Date
        var checked: Date
        var good: Date?
        var past: [Sample] = []

        static let goneCodes: Set<String> = ["file_not_found", "attachment_missing", "item_unavailable", "not_found", "unknown_id", "unknown_item",
                                             "unknown_job", "unknown_ref", "unknown_session"]
        var gone: Bool { error != nil && code.map(Self.goneCodes.contains) == true }

        init(value: JSONValue? = nil, complete: Bool = false, error: String? = nil, code: String? = nil, at: Date = Date()) {
            self.complete = complete
            self.value = value; self.error = error; self.code = code; self.at = at; checked = at; good = error == nil ? at : nil
        }

        init(reply: JSONValue, action: String, at: Date = Date()) {
            let result = ToolResult(reply)
            if result.hasReadEvidence(), !result.isOpen {
                var value = reply.objectValue?["result"] ?? reply
                if case .object(var fields) = value {
                    if fields["ability_run"] != nil, let returned = fields["returned"] {
                        value = returned
                    } else {
                        let run = fields["ability_run"] != nil ? AppToolExecutor.partRunReceipt : []
                        if !run.isEmpty, fields["handed_back"] != nil { fields["remedy"] = nil }
                        for key in ToolResult.doorReceiptFields.union(["calls", "changed"] + run) { fields[key] = nil }
                        value = .object(fields)
                    }
                }
                let answer = ToolResult.stepAnswer(reply)
                let complete = ScriptObservations.coverage(reply, value: answer) == "complete"
                    && ChatToolOutcome.hasReadEvidence(answer, completeOnly: true) && answer.objectValue?["coverage"] != .string("partial")
                self.init(value: value, complete: complete, at: at)
            } else {
                let fields = reply.objectValue ?? [:], inner = fields["result"]?.objectValue ?? [:]
                let code = [inner["error_code"], fields["error_code"], inner["reason"], fields["reason"]].compactMap { $0?.stringValue }.first
                self.init(error: result.failure ?? ChatToolOutcome.explanation(reply) ?? "\(action) gave no complete answer.", code: code, at: at)
            }
        }

        static func reading(_ read: Read, through door: @Sendable (PartFace.Call) async throws -> JSONValue) async -> Outcome {
            do { return Outcome(reply: try await door(read.call), action: read.action) }
            catch { return Outcome(error: (error as? PartCallError)?.message ?? error.localizedDescription, code: (error as? PartCallError)?.code) }
        }

        func holding(_ prior: Outcome?) -> Outcome {
            guard error != nil, value == nil, let prior, let kept = prior.value else { return self }
            var held = Outcome(value: kept, error: error, code: code, at: prior.at)
            held.drawn = prior.drawn
            held.checked = checked
            held.good = prior.good
            return held
        }

        func after(_ prior: Outcome?, now: Date = Date()) -> Outcome {
            var next = holding(prior)
            var kept = prior?.past ?? []
            if error == nil, let value, kept.last?.value != value,
               let bytes = try? value.serializedData(pretty: false).count, bytes + Self.sampleFrame <= Self.pastBytes {
                kept.append(Sample(at: at, value: value, bytes: bytes + Self.sampleFrame))
            }
            kept.removeAll { now.timeIntervalSince($0.at) > Self.pastSpan }
            if kept.count > Self.pastMost { kept.removeFirst(kept.count - Self.pastMost) }
            var bytes = kept.reduce(0) { $0 + $1.bytes }
            while bytes > Self.pastBytes, !kept.isEmpty { bytes -= kept.removeFirst().bytes }
            next.past = kept
            return next
        }

        func same(as other: Outcome) -> Bool {
            value == other.value && complete == other.complete && error == other.error && code == other.code && drawn == other.drawn
        }

        func stale(every: Double?, at now: Date) -> Bool {
            guard value != nil else { return false }
            if error != nil { return true }
            guard let good else { return false }
            return Self.stale(age: now.timeIntervalSince(good), every: every)
        }

        static func stale(age: TimeInterval, every: Double?) -> Bool {
            guard let every else { return false }
            return age > every * staleAfter
        }

        func json(every: Double?, at now: Date, aged: Bool, room: Int = Outcome.pastBytes) -> JSONValue {
            let lapsed = stale(every: every, at: now)
            var fields: [String: JSONValue] = ["at": .string(LiveFaces.stamp(at)), "stale": .bool(lapsed)]
            if lapsed, let good { fields["confirmed"] = .string(LiveFaces.stamp(good)) }
            if let value { fields["value"] = value } else if error == nil { fields["value"] = .null }
            if let error { fields["error"] = .string(error) }
            else if !complete { fields["partial"] = .bool(true) }
            if aged { fields["age"] = .int(Int64(max(0, now.timeIntervalSince(good ?? at)).rounded())) }
            guard room > 0, !past.isEmpty else {
                fields["past"] = .array([])
                return .object(fields)
            }
            var left = room
            let recent = past.reversed().filter { now.timeIntervalSince($0.at) <= Self.pastSpan }.prefix { sample in
                left -= sample.bytes
                return left >= 0
            }
            fields["past"] = .array(recent.reversed().map { sample in
                var entry: [String: JSONValue] = ["at": .string(LiveFaces.stamp(sample.at)), "value": sample.value]
                if aged { entry["age"] = .int(Int64(max(0, now.timeIntervalSince(sample.at)).rounded())) }
                return .object(entry)
            })
            return .object(fields)
        }

        var said: String {
            if let error {
                return "failed (read \(LiveFaces.stamp(checked))): \(error)"
                    + (value == nil ? "" : "; the face keeps its last answer, from \(LiveFaces.stamp(at)), marked stale")
            }
            return "answered at \(LiveFaces.stamp(at))" + (checked > at ? ", the same answer when last read at \(LiveFaces.stamp(checked))" : "")
        }

        static func json(_ results: [String: Outcome], reads: [String: Read], at now: Date, aged: Bool = true, beside: JSONValue = .null) -> JSONValue {
            let bare = results.reduce(into: [String: JSONValue]()) { $0[$1.key] = $1.value.json(every: reads[$1.key]?.every, at: now, aged: aged, room: 0) }
            let histories = results.values.count { !$0.past.isEmpty }
            guard histories > 0 else { return .object(bare) }
            let used = (try? JSONValue.array([.object(bare), beside]).serializedData(pretty: false).count) ?? inputBytes
            let share = max(0, inputBytes - used) / histories
            guard share > 0 else { return .object(bare) }
            return .object(results.reduce(into: [String: JSONValue]()) {
                $0[$1.key] = $1.value.json(every: reads[$1.key]?.every, at: now, aged: aged, room: min(pastBytes, share))
            })
        }
    }

    static func stamp(_ date: Date) -> String { date.formatted(.iso8601) }
}
