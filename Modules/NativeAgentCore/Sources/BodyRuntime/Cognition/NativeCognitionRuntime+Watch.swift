import Foundation
import DeskCore
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `NativeCognitionRuntime+Watch.swift` | Compare the chosen fields of a carried read with its last observed window and hand back the change with the read's evidence. A window that cannot be read is told once, then rests until it reads again |

extension NativeCognitionRuntime {
    struct WatchReading {
        let receipt: JSONValue
        let observation: MyQueueCarried.Watch?
        let quiet: Bool

        init(_ receipt: JSONValue, finished: Bool, watching paths: [String], item: DeskItem, before: MyQueueCarried.Watch?) {
            let stamp = MyQueueReady.stamp(item)
            let last = before?.stamp == stamp ? before : nil
            guard finished else {
                self.receipt = receipt
                observation = .missing(last, stamp: stamp)
                quiet = last?.missed == true
                return
            }
            let answer = ToolResult.stepAnswer(receipt)
            var report = receipt.objectValue?.filter { key, _ in
                ["action", "dispatch_receipt_id", "dispatch_receipt_source", WhoseWords.key, WhoseWords.sightKey].contains(key)
            } ?? [:]
            if let whose = WhoseWords.recorded(in: receipt) { report[WhoseWords.key] = .array(whose.map(JSONValue.string)) }
            let scope = ScriptObservations.coverage(receipt, value: answer)
            let prior = last?.fields == .null ? nil : last
            do {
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
                let earlySignal = prior == nil && MyQueue.entry(item).map { !MyQueue.releaseNotes(for: $0).isEmpty } == true
                quiet = diff == nil && !earlySignal
                report["coverage"] = .string(coverage)
                if earlySignal {
                    report["status"] = .string("unknown")
                    report["detail"] = .string("A signal arrived before my first reading. I saved that reading but cannot tell what changed yet.")
                } else {
                    report["status"] = .string("completed")
                    report["summary"] = .string(diff ?? (prior == nil ? "First reading" : "Unchanged"))
                }
            } catch {
                observation = .missing(last, stamp: stamp)
                quiet = last?.missed == true
                report["status"] = .string("failed")
                report["detail"] = .string(error.localizedDescription)
            }
            self.receipt = .object(report)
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
