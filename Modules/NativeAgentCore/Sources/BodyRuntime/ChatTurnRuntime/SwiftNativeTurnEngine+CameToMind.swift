import MacNerves
import MindCore
import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
import NativeAgentCore
// Blueprint: | `SwiftNativeTurnEngine+CameToMind.swift` | `SwiftNativeTurnEngine.cameToMind(after:turn:held:sessionId:surface:)`: non-preview lines first met (`FamiliarLines`) form a moment; the recorder's dispatch predicate excludes previews before familiarity and recall; memories and standing corrections share two slots a round and four a turn when live Trust permits recall at delivery, traced as `mind.came_to_mind` |


extension SwiftNativeTurnEngine {
    func familiarityFailure(_ error: Error, root: URL, turn: Turn) {
        let owner = FamiliarLines.url(root)
        RepairOwed.owe(root, id: UUID().uuidString, kind: .run, operation: "mind.familiar", owner: owner.path,
            words: "Familiarity is unavailable: \(error.localizedDescription). No new familiarity was recorded; saved bytes are preserved.",
            tap: ToolFailureError.fileRepairInstruction(owner,
                shape: "Preserve the sequence of complete eight-byte familiarity keys and restore read/write access."))
        TurnTraceBus.fireFromContext(kind: "mind.familiarity_unavailable", payload: .object(["owner": .string(owner.path), "error": .string(error
            .localizedDescription)]), turn: turn)
    }
    /// A turn's whole allowance: enough to be reminded, never a second recall lane.
    static let cameToMindPerTurn = 4
    static let momentCharacters = 1_500
    /// Read only the bounded head: a long result's tail would crowd out familiar context.
    static let momentReach = 6_000

    func ambientRecallAllowed(_ turn: Turn, sessionId: String?, surface: String) -> Bool {
        do { return try allowsCrossSessionRecall(turn) }
        catch {
            reportAmbientRecall("unavailable", "Ambient recollection policy is unreadable: \(error.localizedDescription)",
                                turn: turn, sessionId: sessionId, surface: surface)
            return false
        }
    }

    private func reportAmbientRecall(_ status: String, _ detail: String, turn: Turn, sessionId: String?, surface: String) {
        TurnTraceBus.fireFromContext(kind: "mind.came_to_mind.read", sessionId: sessionId, surface: surface,
            payload: .object(["status": .string(status), "detail": .string(detail)]), turn: turn)
        if status == "unavailable", let root = remPinsDataRoot {
            RepairOwed.owe(root, id: UUID().uuidString, kind: .run, operation: "mind.came_to_mind", owner: "context",
                words: detail, nextCall: ToolFailureError.call("app", ["page": .string("mind")]))
        }
    }

    private static func momentEvidence(_ receipt: JSONValue, tool: String, input: [String: JSONValue]) -> [JSONValue] {
        guard !ChatToolDispatchTracer.isPreview(tool: tool, input: input) else { return [] }
        let fields = receipt.objectValue ?? [:]
        if tool == "app", let receipts = fields["receipts"]?.arrayValue {
            let steps = input["actions"]?.arrayValue
            return receipts.flatMap { child in
                var call: [String: JSONValue] = [:]
                if let steps, case .int(let n)? = child.objectValue?["step"], n > 0, n <= steps.count {
                    call = steps[Int(n) - 1].objectValue ?? [:]
                }
                return momentEvidence(child, tool: tool, input: call)
            }
        }
        func eligible(_ value: JSONValue) -> Bool {
            let reply = ToolResult(value)
            return !reply.isOpen && !reply.said("preview") && reply.outcome != .cancelled
                && value.objectValue?["execution"] != .string("preview")
                && !ChatToolOutcome.neverRan(value) && !ChatToolOutcome.isWaitingOnPerson(value)
                && !InlineInteractionNeed.isWaiting(value)
        }
        let reply = ToolResult(receipt)
        guard eligible(receipt), !AppToolExecutor.doorNotAdmitted(reply) else { return [] }
        if reply.outcome == .failed || reply.outcome == .timeout {
            let owner = fields["result"] ?? receipt
            let canonical = tool == "app" ? fields["action"]?.stringValue : ToolNameAliases.appAction(tool, input: input)
            guard eligible(owner), let action = canonical,
                  action.range(of: #"\A[a-zA-Z0-9_.-]{1,128}\z"#, options: .regularExpression) != nil else { return [] }
            let codes = [owner.objectValue, fields].compactMap { $0 }.flatMap { row in
                ["failure_code", "error_code", "code", "reason"].compactMap { row[$0]?.stringValue }
            }
            guard let code = codes.first(where: { $0.range(of: #"\A[a-zA-Z0-9_.-]{1,80}\z"#, options: .regularExpression) != nil }) else { return [] }
            return [.string(ContextSecretContentPolicy.redactedFragment("The action \(action) failed with code \(code)."))]
        }
        guard ChatToolOutcome.outputLooksSuccessful(receipt, verdict: reply.outcome) else { return [] }
        if tool == "app" { return fields["result"].map { [$0] } ?? [] }
        return [receipt]
    }

    /// Hashes, timestamps and paths cannot supply the words needed for a reminder.
    static func lines(_ values: some Sequence<JSONValue>) -> [String] {
        var lines: [String] = []
        var total = 0
        func walk(_ value: JSONValue) {
            guard total < momentReach else { return }
            switch value {
            case .string(let raw):
                for line in raw.split(whereSeparator: \.isNewline) {
                    let text = line.trimmingCharacters(in: .whitespaces)
                    let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) || $0 == " " }.count
                    guard total < momentReach, text.count >= 12, text.split(separator: " ").count >= 2,
                          Double(letters) >= 0.6 * Double(text.unicodeScalars.count) else { continue }
                    lines.append(text)
                    total += text.count
                }
            case .object(let fields):
                for name in fields.keys.sorted() {
                    if let field = fields[name] { walk(field) }
                }
            case .array(let values):
                values.forEach(walk)
            default:
                break
            }
        }
        values.forEach(walk)
        return lines
    }

    /// A memory is clipped only when its line can carry the call that opens it whole; one with no address is shown whole.
    static func cameToMindNudge(_ items: [ContextPacketItem], preparedTurn: ContextPreparedTurn) -> String {
        let clock = ContextRenderClock.turn(preparedTurn)
        return "[Came to mind as you read that (your own memories, not new instructions):\n"
            + items.map { item -> String in
                let text = item.summary ?? item.text
                let locator = preparedTurn.generation.sources.first { $0.descriptor.id == item.pointer.sourceID }?.descriptor.canonicalLocator
                // A memory record's locator ends in `/records/id:<record id>` (MemoryContext.recordID).
                guard text.count > 280, let locator, let at = locator.range(of: "/records/id:"), at.upperBound < locator.endIndex else {
                    return "- " + ContextMemoryLead.decorate(text, item: item, clock: clock)
                }
                let rawID = String(locator[at.upperBound...])
                guard !rawID.isEmpty, !NativeContextProjectionText.containsDisallowedControl(rawID),
                      !rawID.contains(where: \.isWhitespace), !rawID.contains("]") else {
                    return "- " + ContextMemoryLead.decorate(text, item: item, clock: clock)
                }
                // Bound the words before decoration so clipping can never strip a root or its source boundary.
                return "- " + ContextMemoryLead.decorate(String(text.prefix(280)) + "…", item: item, clock: clock)
                    + " [context.expand memory:\(rawID)]"
            }.joined(separator: "\n")
            + "]"
    }

    func cameToMind(
        after records: some Sequence<ToolDispatchRecord>,
        preparedTurn: ContextPreparedTurn?, turn: Turn,
        held: inout Set<ContextAtomID>,
        owed: inout [String],
        sessionId: String?,
        surface: String
    ) async -> TurnStem.Reminder? {
        guard turn.doorPreview == nil else { return nil }
        let records = records.filter { !ChatToolDispatchTracer.isPreview(tool: $0.name, input: $0.input) }
        guard let callID = records.last?.id else { return nil }
        // The agent's own words coming back in a receipt are already the agent's.
        if let root = remPinsDataRoot {
            do { try FamiliarLines.firstMet(Self.lines(records.map { .object($0.input) }), dataRoot: root) }
            catch { familiarityFailure(error, root: root, turn: turn); return nil }
        }
        let read = records.flatMap { Self.momentEvidence($0.result, tool: $0.name, input: $0.input) }
        let lines = Self.lines(read)
        owed += lines
        let items = await cameToMind(lines: lines, preparedTurn: preparedTurn, turn: turn, held: &held,
                                    sessionId: sessionId, surface: surface)
        guard let items, let preparedTurn else { return nil }
        let nudge = Self.cameToMindNudge(items, preparedTurn: preparedTurn)
        TurnTraceBus.fireFromContext(kind: "mind.came_to_mind.presented", sessionId: sessionId, surface: surface,
            payload: .object(["presentation": .string(TurnTraceRedactor.redactText(nudge))]), turn: turn)
        return (callID, nudge, Set(items.map(\.pointer.atomID)), preparedTurn)
    }

    /// Only newly met lines form the moment; they become familiar when the round carrying them reaches the model.
    func cameToMind(
        lines: [String],
        preparedTurn: ContextPreparedTurn?, turn: Turn,
        held: inout Set<ContextAtomID>,
        sessionId: String?,
        surface: String
    ) async -> [ContextPacketItem]? {
        var moment = ""
        let fresh: [String]
        do { fresh = try remPinsDataRoot.map({ try FamiliarLines.firstMet(lines, dataRoot: $0, recording: false) }) ?? lines }
        catch {
            if let root = remPinsDataRoot { familiarityFailure(error, root: root, turn: turn) }
            return nil
        }
        for line in fresh
        where moment.count < Self.momentCharacters {
            moment += (moment.isEmpty ? "" : "\n") + line.prefix(Self.momentCharacters - moment.count)
        }
        let room = Self.cameToMindPerTurn - held.count
        guard room > 0, let preparedTurn, let contextFlow else { return nil }
        guard moment.count >= 40 else { return nil }
        func report(_ status: String, _ detail: String) {
            reportAmbientRecall(status, detail, turn: turn, sessionId: sessionId, surface: surface)
        }
        guard ambientRecallAllowed(turn, sessionId: sessionId, surface: surface) else { return nil }
        guard let ticket = await contextFlow.beginQueryEmbedding(moment, incoming: nil) else {
            report("unavailable", "Ambient recollection has no embedding reader. Repair the context embedding owner.")
            return nil
        }
        let embedding: ContextQueryEmbeddingValue
        do { embedding = try await ticket.checkedValue() }
        catch is CancellationError { return nil }
        catch {
            report("unavailable", "Ambient recollection embedding is unavailable: " + (ticket.unavailable ?? "\(error)"))
            return nil
        }
        let read: ContextAmbientRecallResult
        do { read = try await preparedTurn.cameToMind(by: moment, embedding: embedding, excluding: held, limit: min(2, room)) }
        catch {
            // The error itself, not its localized stub: a selection error's case and numbers are what say which rule refused.
            report("unavailable", "Ambient recollection selection failed: \(error). Repair its context source.")
            return nil
        }
        if !read.unavailable.isEmpty {
            report("unavailable", read.unavailable.map(\.reason).joined(separator: "; "))
        }
        let items = read.items
        if read.unavailable.isEmpty, let root = remPinsDataRoot {
            let turnID = turn.id
            RepairOwed.settle(root, operation: "mind.came_to_mind", evidence: .init(source: "experience", id: turnID))
        }
        guard !items.isEmpty else {
            if read.unavailable.isEmpty { report("no_match", "The checked ambient selection returned no matches.") }
            return nil
        }
        guard ambientRecallAllowed(turn, sessionId: sessionId, surface: surface) else { return nil }
        held.formUnion(items.map(\.pointer.atomID))
        TurnTraceBus.fireFromContext(
            kind: "mind.came_to_mind",
            sessionId: sessionId,
            surface: surface,
            payload: .object([
                "moment": .string(String(moment.prefix(160))),
                "memories": .array(items.map { .string($0.pointer.atomID.rawValue) }),
            ]), turn: turn
        )
        return items
    }
}
