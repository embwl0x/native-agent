import Foundation
import DeskCore
import MacNerves
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Watch.swift` | Compare one answer across observations, from selected fields or a pure question over named reads. Only changed facts and newly unavailable readings reach the agent |

extension NativeCognitionRuntime {
    struct WatchReading {
        let receipt: JSONValue
        let observation: MyQueueCarried.Watch?
        let quiet: Bool

        static func observe(_ names: [String], entry: MyQueue.Entry, previous: MyQueueCarried.Run?,
                            at: Date, engine: NativeAgentEngine) async -> Self {
            let stamp = MyQueueReady.stamp(entry.item)
            let last = previous?.watch?.stamp == stamp ? previous?.watch : nil
            if let question = entry.step.question {
                return await ask(question, entry: entry, previous: previous, last: last, at: at, engine: engine)
            }
            let receipt = await PartWakeCoordinator.runCarried(entry, engine: engine)
            let result = HabitResult(receipt)
            guard result.answered else {
                var review = receipt.objectValue?.filter { key, _ in
                    ["action", "status", "reason", "effects", "dispatch_receipt_id", "dispatch_receipt_source", "approval_id"].contains(key)
                } ?? [:]
                review["detail"] = .string(ChatToolOutcome.explanation(receipt) ?? "The watch needs review before it can compare this reading.")
                if result.unknownEffects { review["effects"] = .string("unknown") }
                return Self(.object(review), observation: last, quiet: false)
            }
            return Self(receipt, finished: result.finished, watching: names, item: entry.item, last: last)
        }

        private init(_ receipt: JSONValue, observation: MyQueueCarried.Watch?, quiet: Bool) {
            self.receipt = receipt
            self.observation = observation
            self.quiet = quiet
        }

        private init(_ receipt: JSONValue, finished: Bool, watching paths: [String], item: DeskItem, last: MyQueueCarried.Watch?) {
            let stamp = MyQueueReady.stamp(item)
            let answer = ToolResult.stepAnswer(receipt)
            var report = receipt.objectValue?.filter { key, _ in
                ["action", "dispatch_receipt_id", "dispatch_receipt_source", WhoseWords.key, WhoseWords.sightKey].contains(key)
            } ?? [:]
            if let whose = WhoseWords.recorded(in: receipt) { report[WhoseWords.key] = .array(whose.map(JSONValue.string)) }
            let scope = ScriptObservations.coverage(receipt, value: answer)
            let prior = last?.fields == .null ? nil : last
            do {
                guard finished else {
                    throw PersistenceCoreError.ioFailure(ChatToolOutcome.explanation(receipt) ?? "The watched read failed.")
                }
                guard scope != "clipped", ChatToolOutcome.hasReadEvidence(answer, completeOnly: true, withinPage: true),
                      answer.objectValue?["coverage"] != .string("partial") else {
                    throw PersistenceCoreError.ioFailure("I couldn't compare a complete reading of the watched window.")
                }
                let selection = try Self.selection(paths, in: answer)
                let text = try ProviderToolResultPage.redactedText(selection.serialize(pretty: false))
                let current = try JSONValue.parse(Data(text.utf8))
                let call = MyQueue.entry(item)?.step.action?.objectValue
                let rolling = WorkRows.rollingLists(in: answer, for: call)
                let pages = Self.pages(paths, in: answer, scope: scope, rolling: rolling)
                let coverage = pages.isEmpty ? "complete" : "partial"
                let diff = prior.flatMap { old in
                    WorkRows.news(in: current, since: old.fields, primary: nil, looked: [],
                                  matching: true, partial: coverage != "complete" || old.coverage != "complete", watching: true,
                                  pages: pages.union(old.pages ?? (old.coverage == "complete" ? [] : Set(paths))))
                }
                observation = MyQueueCarried.Watch(stamp: stamp, fields: current, coverage: coverage, pages: pages)
                quiet = diff == nil
                report["coverage"] = .string(coverage)
                report["status"] = .string("completed")
                report["summary"] = .string(diff ?? (prior == nil ? "First reading" : "Unchanged"))
            } catch {
                observation = .missing(last, stamp: stamp)
                quiet = last?.missed == true
                report["status"] = .string("failed")
                report["detail"] = .string(error.localizedDescription)
            }
            self.receipt = .object(report)
        }

        private static func ask(_ question: [String: JSONValue], entry: MyQueue.Entry, previous: MyQueueCarried.Run?,
                                last: MyQueueCarried.Watch?, at: Date, engine: NativeAgentEngine) async -> Self {
            let stamp = MyQueueReady.stamp(entry.item)
            let id = "watch-" + entry.item.handle
            var cache: [String: JSONValue] = [:]
            var scope: String?
            do {
                let reads = try LiveFaces.Read.declaration(question["reads"] ?? .null, watching: true)
                guard let source = question["code"]?.nonblankString, !reads.isEmpty else {
                    throw PartCallError(code: "bad_question", message: "Give reads and code defining face(input).")
                }
                let step = entry.step
                scope = try JSONValue.array([step.peers, step.elevated, step.fileAccessCeiling?.modes ?? []].map {
                    .array($0.sorted().map(JSONValue.string))
                }).serializedSHA256()
                let prior = last?.scope == scope ? last : nil
                let before = prior?.reads ?? [:]
                let signals = MyQueue.releasedSignals(entry, through: at)
                let tick = IntentionClock.occurrence(step, at: at)
                let then = previous?.once.flatMap(MyQueueCarried.occurrenceDate) ?? .distantPast
                let rhythm = tick.map { $0 > then } == true
                let now = Date()
                var due: [String] = []
                for name in reads.keys.sorted() {
                    guard let read = reads[name] else { continue }
                    let patterns: [String]
                    if read.on.isEmpty, case .signal(let pattern)? = MyQueue.when(entry) { patterns = [pattern] }
                    else { patterns = read.on }
                    let signalled = signals.contains { signal in
                        patterns.contains { MyQueue.signalMatches(signal, pattern: $0, dataRoot: engine.dataRoot) }
                    }
                    let held = before[name]?.objectValue
                    let date = held?["at"]?.stringValue.flatMap(DeskClock.parseISO)
                    let age = date.map { now.timeIntervalSince($0) }
                    let elapsed = read.every.map { (age ?? .infinity) >= $0 } ?? false
                    let valid = held?["error"]?.stringValue != nil || (held?["stale"] == .bool(false) && held?["value"] != nil)
                    if !valid || date == nil || signalled || elapsed || (rhythm && read.on.isEmpty && read.every == nil) {
                        due.append(name)
                    } else { cache[name] = before[name] }
                }
                var pending = Array(due.reversed())
                while true {
                    try Task.checkCancellation()
                    if let name = pending.popLast(), let read = reads[name] {
                        let receipt = await PartWakeCoordinator.runCarried(entry, engine: engine, read: read)
                        cache[name] = sample(receipt, read: read)
                    }
                    let current = Date()
                    var inputs = cache
                    for (name, sample) in cache {
                        guard var held = sample.objectValue, let at = held["at"]?.stringValue.flatMap(DeskClock.parseISO) else { continue }
                        let age = max(0, current.timeIntervalSince(at))
                        held["age"] = .int(Int64(age.rounded()))
                        if LiveFaces.Outcome.stale(age: age, every: reads[name]?.every), held["error"] == nil {
                            held["stale"] = .bool(true)
                            held["value"] = nil
                            held["error"] = .string("stale")
                        }
                        inputs[name] = .object(held)
                    }
                    for name in pending { inputs[name] = .object(["stale": .bool(true)]) }
                    let input = JSONValue.object(["reads": .object(inputs), "now": .string(LiveFaces.stamp(current)),
                                                 "controls": .object([:]), "contents": .array([])])
                    let prepared = try await Parts(root: engine.dataRoot).prepareFace(id: id, input: input)
                    let safe = prepared.value.objectValue?["reads"]?.objectValue ?? [:]
                    let projection = try await ConversationPanes.coded(source, id: id, input: prepared, tools: engine.tools, watching: true)
                    guard let answer = projection.answer else { throw PartCallError(code: "bad_question", message: "The question gave no answer.") }
                    guard answer.stands || pending.isEmpty else { continue }
                    var observed = safe.filter { !pending.contains($0.key) }
                    for name in pending {
                        guard let error = before[name]?.objectValue?["error"] else { continue }
                        observed[name] = .object(["error": error, "stale": .bool(true)])
                    }
                    return Self(answer: answer, reads: observed, last: prior, stamp: stamp, scope: scope)
                }
            } catch {
                let prior = last?.scope == scope ? last : nil
                let broken = MyQueueCarried.Watch(stamp: stamp, fields: prior?.fields ?? .null, coverage: "none", missed: true, scope: scope)
                let reason = TextClipping.ellipsized(TurnTraceRedactor.redactText(error.localizedDescription), Happening.wordsLimit)
                return Self(.object(["status": .string("failed"), "detail": .string(reason)]), observation: broken, quiet: prior?.missed == true)
            }
        }

        private static func sample(_ receipt: JSONValue, read: LiveFaces.Read) -> JSONValue {
            let attempt = HabitResult(receipt)
            let result = LiveFaces.Outcome(reply: receipt, action: read.action)
            let at = Date()
            var sample: [String: JSONValue] = ["at": .string(LiveFaces.stamp(at)), "age": .int(0)]
            if attempt.finished, result.complete, let value = result.value, value != .null {
                sample["value"] = value
                sample["stale"] = .bool(false)
            } else {
                sample["stale"] = .bool(true)
                let why = result.code ?? receipt.objectValue?["reason"]?.stringValue ?? "no complete answer"
                sample["error"] = .string(TextClipping.ellipsized(TurnTraceRedactor.redactText(why), ViewLine.limit))
            }
            if let whose = WhoseWords.recorded(in: receipt) { sample[WhoseWords.key] = .array(WhoseWords.shown(whose).map(JSONValue.string)) }
            return .object(sample)
        }

        private init(answer: ConversationPanes.Answer, reads: [String: JSONValue], last: MyQueueCarried.Watch?, stamp: String, scope: String?) {
            let before = last?.fields.objectValue
            let prior = before?["answer"]?.stringValue
            let facts = before?["facts"]?.objectValue ?? [:]
            let failed = reads.filter { $0.value.objectValue?["error"] != nil }
            let newFailures = failed.keys.sorted().compactMap { name -> String? in
                guard last?.reads?[name]?.objectValue?["error"] == nil,
                      let cause = failed[name]?.objectValue?["error"]?.stringValue else { return nil }
                return name + " (" + cause + ")"
            }
            let missing = !answer.unknown.isDisjoint(with: failed.keys)
            let changed = !missing && (prior.map { $0 != answer.verdict } ?? answer.stands)
            let fields = missing && prior != nil ? (last?.fields ?? .null) : answer.value
            observation = MyQueueCarried.Watch(stamp: stamp, fields: fields, coverage: answer.stands ? "complete" : "partial",
                                               reads: reads, scope: scope)
            quiet = !changed && newFailures.isEmpty
            var report: [String: JSONValue] = [:]
            if changed {
                var changes: [String] = []
                for name in Set(facts.keys).union(answer.facts.keys).sorted() {
                    let old = facts[name]?.objectValue?["is"]?.boolValue
                    let fact = answer.facts[name]?.objectValue
                    let test = fact?["is"]?.boolValue
                    guard test != old, test != nil || answer.unknown.contains(name) else { continue }
                    if old == nil, prior != nil, let value = reads[name]?.objectValue?["value"],
                       last?.reads?[name]?.objectValue?["value"] == value { continue }
                    let words = fact?["words"]?.stringValue ?? test.map { $0 ? "yes" : "no" } ?? "unknown"
                    let time = reads[name]?.objectValue?["at"]?.stringValue.map { " at " + $0 } ?? ""
                    changes.append(name + " " + words + time)
                }
                report["before"] = prior.map(JSONValue.string) ?? .null
                report["moved"] = .array(changes.map(JSONValue.string))
                report["answer"] = .string(answer.verdict)
                let whose = Set(reads.values.flatMap { WhoseWords.labels($0.objectValue?[WhoseWords.key]) })
                if !whose.isEmpty { report[WhoseWords.key] = .array(WhoseWords.shown(whose.sorted()).map(JSONValue.string)) }
            }
            if !newFailures.isEmpty {
                report["detail"] = .string("I couldn’t read " + newFailures.joined(separator: ", ") + ".")
            }
            if changed && answer.stands { report["status"] = .string("completed") }
            else { report["status"] = .string(newFailures.isEmpty ? "unknown" : "failed") }
            receipt = .object(report)
        }

        static func summary(_ receipt: JSONValue) -> String? {
            let fields = receipt.objectValue
            if let summary = fields?["summary"]?.stringValue { return summary }
            guard let answer = fields?["answer"]?.stringValue, fields?["moved"]?.arrayValue != nil else { return nil }
            let before = fields?["before"]?.stringValue ?? "unread"
            var summary = [before + " → " + answer] + JSONValue.stringArray(fields?["moved"])
            if let detail = fields?["detail"]?.stringValue { summary.append(detail) }
            return summary.joined(separator: " · ")
        }

        private static func pages(_ paths: [String], in answer: JSONValue, scope: String, rolling: Set<String>) -> Set<String> {
            guard let fields = answer.objectValue else { return scope == "complete" ? [] : Set(paths) }
            let named = fields.keys.contains { AppToolExecutor.doorNamedList($0) != nil }
            return Set(paths.filter { path in
                let key = path.components(separatedBy: ".")[0]
                if rolling.contains(key) { return true }
                guard named else { return scope != "complete" }
                var carried = AppToolExecutor.doorCarried(fields, for: key, leaf: true)
                carried[key] = fields[key]
                return AppToolExecutor.doorReadsOn(carried) == true
            })
        }

        private static func selection(_ paths: [String], in answer: JSONValue) throws -> JSONValue {
            var fields: [String: JSONValue] = [:]
            for path in paths {
                var value = answer
                for key in path.components(separatedBy: ".") {
                    if let text = value.stringValue { value = try JSONValue.parse(Data(text.utf8)) }
                    guard let part = value.objectValue?[key], part != .null else {
                        throw PersistenceCoreError.ioFailure("I couldn't read the watched field " + path + ".")
                    }
                    value = part
                }
                if path == "text", let text = value.stringValue {
                    let content = answer.objectValue?["coverage"]?.objectValue?["content_type"]?.stringValue
                    let mime = content?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
                    if (mime == "application/json" || mime?.hasSuffix("+json") == true),
                       answer.objectValue?["selection"]?.objectValue?["whole_text_returned"] == .bool(true) {
                        value = try JSONValue.parse(Data(text.utf8))
                        guard value != .null else { throw PersistenceCoreError.ioFailure("The address returned no data.") }
                    } else if text.contains(where: \.isNewline) {
                        value = .array(text.components(separatedBy: .newlines).map(JSONValue.string))
                    }
                }
                fields[path] = value
            }
            return .object(fields)
        }
    }
}
