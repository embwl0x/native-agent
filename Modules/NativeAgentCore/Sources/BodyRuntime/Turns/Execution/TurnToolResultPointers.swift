import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore
import MindCore
import MacNerves
// Blueprint: | `TurnToolResultPointers.swift` | `TurnToolResultPointers`: tool results as handles to their exact retained bytes, each named by its message and block. `usedResults` prices finished results the model already answered after, oldest first, before saving the chosen handles; `fit` keeps a request inside the model's physical limit, letting go of thoughts, then results, then the oldest pictures. A result whose handle cannot be saved stays whole and is counted |

enum TurnToolResultPointers {
    struct Candidate: Sendable {
        let wire: [LLMMessage]
        let base: SessionContextRequest
    }

    struct Fit: Sendable {
        var pictures: TurnPictures
        var candidate: Candidate
        var size: SessionContextMeasurement
        var checks: Int
    }

    struct UsedResults: Sendable {
        let original: [LLMMessage]
        var replacements: [(index: Int, block: Int, pointer: ProviderToolResultPage.Pointer, saving: Int)] = []
        var unsaved = 0
        var savedCount = 0
        var next = (index: 0, block: 0)

        var messages: [LLMMessage] {
            var projected = original
            for (index, block, pointer, _) in replacements {
                projected[index] = projected[index].replacingResult(at: block, with: pointer.words)
            }
            return projected
        }

        func limited(to target: Int) -> Self {
            var plan = self, remaining = target
            plan.replacements = []
            for replacement in replacements {
                guard remaining > 0 else { break }
                plan.replacements.append(replacement)
                remaining -= replacement.saving
            }
            return plan
        }

        func saving(first count: Int, for turn: Turn) async throws -> Self {
            guard count > savedCount else { return self }
            var available = self
            available.replacements.removeLast(replacements.count - savedCount)
            for replacement in replacements[savedCount..<count] {
                try Task.checkCancellation()
                do {
                    try await replacement.pointer.save(for: turn)
                    available.replacements.append(replacement)
                } catch {
                    try Task.checkCancellation()
                    available.unsaved += 1
                }
            }
            available.savedCount = available.replacements.count
            available.replacements.append(contentsOf: replacements.dropFirst(count))
            return available
        }
    }

    private static func paths(_ id: String, records: [ToolDispatchRecord], turn: Turn) -> [ResultReading.Path] {
        let calls = records.filter { $0.id == id }
        guard calls.count == 1, let call = calls.first else { return [] }
        return ResultReading.sources(call.result, name: call.name, input: call.input, turn: turn).words
    }

    @concurrent static func usedResults(in available: UsedResults, releasing characters: Int, dataRoot: URL,
                                       records: [ToolDispatchRecord], turn: Turn) async throws -> UsedResults {
        var plan = available
        let messages = plan.original
        var released = plan.replacements.reduce(0) { $0 + $1.saving }
        guard released < characters, let answered = messages.lastIndex(where: { $0.role == .assistant }) else { return plan }
        for index in plan.next.index..<answered {
            let content = messages[index].content
            for at in plan.next.block..<content.count {
                guard released < characters else { return plan }
                try Task.checkCancellation()
                plan.next = (index, at + 1)
                guard case .toolResult(let id, let body, false) = content[at], finished(body) else { continue }
                do {
                    guard let pointer = try ProviderToolResultPage.pointer(for: body, dataRoot: dataRoot,
                        paths: paths(id, records: records, turn: turn)) else { continue }
                    let saving = body.count - pointer.words.count
                    plan.replacements.append((index, at, pointer, saving))
                    released += saving
                } catch { plan.unsaved += 1 }
            }
            plan.next = (index + 1, 0)
        }
        return plan
    }

    private static func finished(_ body: String) -> Bool {
        guard let value = try? JSONValue.parse(Data(body.utf8)) else { return true }
        if let fields = value.objectValue, fields["provider_projection"] != nil {
            return fields["original_result_class"] == .string(ChatToolOutcome.ExactResultClass.succeeded.rawValue) && fields["original_status"] == nil
        }
        return [value, ToolResult.stepAnswer(value)].allSatisfy { answer in
            let reply = ToolResult(answer)
            guard answer.objectValue.flatMap({ ActCame(in: $0) }).map({ $0.to == .done }) ?? true, case .result(.succeeded) = reply.activityVerdict else { return false }
            return !reply.isOpen
        }
    }

    private static func checked(_ pictures: TurnPictures, after checks: Int, prepare: @Sendable ([LLMMessage]) throws -> Candidate,
                                measure: @Sendable (Candidate) async throws -> SessionContextMeasurement) async throws -> Fit {
        let candidate = try prepare(pictures.messages)
        return Fit(pictures: pictures, candidate: candidate, size: try await measure(candidate), checks: checks + 1)
    }

    static func fit(_ pictures: TurnPictures, records: [ToolDispatchRecord], window: Int, dataRoot: URL, surface: String, sessionID: String?, turn: Turn,
                    prepare: @Sendable ([LLMMessage]) throws -> Candidate,
                    measure: @Sendable (Candidate) async throws -> SessionContextMeasurement
    ) async throws -> Fit {
        func fits(_ size: SessionContextMeasurement) -> Bool {
            size.tokens <= ContextBudgetPolicy.physicalInputTokens(windowTokens: window, outputTokens: size.outputTokens)
        }
        var fit = try await checked(pictures, after: 0, prepare: prepare, measure: measure)
        let before = fit.size
        guard !fits(before) else { return fit }
        let thoughts = pictures.messages.reduce(0) { $0 + $1.reasoningCount }
        if thoughts > 0 {
            var next = fit.pictures
            next.messages = next.messages.map(\.withoutReasoning)
            fit = try await checked(next, after: fit.checks, prepare: prepare, measure: measure)
        }
        var replaced = 0, unsaved = 0
        results: for (index, message) in fit.pictures.messages.enumerated() {
            for (at, block) in message.content.enumerated() {
                guard !fits(fit.size) else { break results }
                guard case .toolResult(let id, let body, _) = block else { continue }
                try Task.checkCancellation()
                let words: String
                do {
                    guard let pointer = try ProviderToolResultPage.pointer(for: body, dataRoot: dataRoot,
                        paths: paths(id, records: records, turn: turn)) else { continue }
                    try await pointer.save(for: turn)
                    words = pointer.words
                } catch { unsaved += 1; continue }
                replaced += 1
                var next = fit.pictures
                next.messages[index] = next.messages[index].replacingResult(at: at, with: words)
                fit = try await checked(next, after: fit.checks, prepare: prepare, measure: measure)
            }
        }
        while !fits(fit.size) {
            var next = fit.pictures
            guard next.releaseOldest() else { break }
            fit = try await checked(next, after: fit.checks, prepare: prepare, measure: measure)
        }
        record(replaced: replaced, unsaved: unsaved, thoughts: thoughts, before: before, after: fit.size, window: window,
            sessionID: sessionID, surface: surface, turn: turn)
        return fit
    }

    static func record(replaced: Int, unsaved: Int, thoughts: Int = 0, before: SessionContextMeasurement, after: SessionContextMeasurement,
                       window: Int, sessionID: String?, surface: String, turn: Turn) {
        guard replaced + unsaved + thoughts > 0 else { return }
        TurnTraceBus.fireFromContext(kind: "context.tool_result.pointer", sessionId: sessionID, surface: surface, payload: .object([
            "replacedBodies": .int(Int64(replaced)), "unsavedBodies": .int(Int64(unsaved)), "thoughtsLetGo": .int(Int64(thoughts)),
            "inputTokensBefore": .int(Int64(before.tokens)), "inputTokensAfter": .int(Int64(after.tokens)), "windowTokens": .int(Int64(window))
        ]), turn: turn)
    }
}

extension LLMMessage {
    fileprivate func replacingResult(at place: Int, with words: String) -> LLMMessage {
        guard case .toolResult(let id, _, let isError) = content[place] else { return self }
        var blocks = content
        blocks[place] = .toolResult(toolUseId: id, content: words, isError: isError)
        return LLMMessage(role: role, content: blocks)
    }
}
