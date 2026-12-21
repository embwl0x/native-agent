import MacNerves
import MindCore
import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
import NativeAgentCore
// Blueprint: | `TurnEngine+CameToMind.swift` | `TurnEngine.cameToMind(after:turn:held:sessionId:surface:)`: non-preview lines first met (`FamiliarLines`) form a moment; the recorder's dispatch predicate excludes previews before familiarity and recall; memory reads delivered whole are held on the prepared turn first, and a nonempty exact-id read of a source the turn may read is a pursuit when live recall is allowed, evidenced by its own dispatch receipt; successful folded and wrapped owner results form the moment alike; standing agreements the moment meets come before ranked memory in two slots a round and four a turn, never what the turn holds or read, when live Trust permits recall at delivery, traced as `mind.came_to_mind`; a lived moment from an exchange carries the `chat.message` pointer (session and message) to read it |


extension TurnEngine {
    func familiarityFailure(_ error: Error, root: URL, turn: Turn) {
        let owner = FamiliarLines.url(root)
        RepairOwed.owe(root, id: UUID().uuidString, kind: .run, operation: "mind.familiar", owner: owner.path,
            words: "Familiarity is unavailable: \(error.localizedDescription). No new familiarity was recorded; saved bytes are preserved.",
            tap: ToolFailureError.fileRepairInstruction(owner,
                shape: "Preserve the sequence of complete eight-byte familiarity keys and restore read/write access."))
        TurnTraceBus.fireFromContext(kind: "mind.familiarity_unavailable", payload: .object(["owner": .string(owner.path), "error": .string(error
            .localizedDescription)]), turn: turn)
    }
    static let cameToMindPerTurn = 4
    static let momentCharacters = 1_500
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
        guard !assemblyEvidence(input), !assemblyEvidence(fields) else { return [] }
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
        guard tool == "app" else { return [observed(receipt)] }
        return [observed(fields["result"] ?? .object(fields.filter { !doorEnvelope.contains($0.key) }))]
    }

    private static func assemblyEvidence(_ fields: [String: JSONValue]) -> Bool {
        func matches(_ value: JSONValue?) -> Bool {
            let name = JSONValue.trimmedStringOrEmpty(value).lowercased()
            return name == TurnAssembly.action
        }
        return matches(fields["action"]) || (fields["calls"]?.arrayValue ?? []).contains { matches($0.objectValue?["call"]) }
    }

    private static func observed(_ value: JSONValue, input: Bool = false) -> JSONValue {
        switch value {
        case .array(let items): return .array(items.map { observed($0, input: input) })
        case .object(var fields):
            if assemblyEvidence(fields) { return .null }
            if !input, fields["sandbox_mode"] != nil { fields["audit_path"] = nil }
            if !input, fields["image_pixels"] == .bool(true) { fields["note"] = nil }
            return .object(fields.mapValues { observed($0, input: input) })
        default: return value
        }
    }

    private static let doorEnvelope: Set<String> = ["argument_form", "understood", "guide", "dispatch_receipt_id", "dispatch_receipt_source"]

    struct MemoryRead {
        let id: String
        let whole: Bool
        let pursuit: String?
    }

    static func memoryReads(_ receipt: JSONValue, tool: String, input: [String: JSONValue]) -> [MemoryRead] {
        guard let fields = receipt.objectValue else { return [] }
        if tool == "app", let receipts = fields["receipts"]?.arrayValue {
            let steps = input["actions"]?.arrayValue
            return receipts.flatMap { child in
                var call: [String: JSONValue] = [:]
                if let steps, case .int(let n)? = child.objectValue?["step"], n > 0, n <= steps.count {
                    call = steps[Int(n) - 1].objectValue ?? [:]
                }
                return memoryReads(child, tool: tool, input: call)
            }
        }
        if tool == "app", let calls = fields["calls"]?.arrayValue {
            let receiptID = fields["dispatch_receipt_id"]?.stringValue.flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
            return calls.compactMap { call in
                guard let row = call.objectValue, row["status"] == .string("ok"),
                      row["call"] == .string("memory.recall"), let id = row["ids"]?.objectValue?["id"]?.stringValue,
                      let read = row["exact_read"]?.objectValue else { return nil }
                return MemoryRead(id: id, whole: read["whole"] == .bool(true), pursuit: receiptID)
            }
        }
        let action = tool == "app" ? (fields["action"] ?? input["action"])?.stringValue : ToolNameAliases.appAction(tool, input: input)
        guard let action, ["memory.recall", "context.expand"].contains(action), fields["status"] == .string("ok") else { return [] }
        func whole(_ row: [String: JSONValue]) -> Bool { row["content"]?.stringValue != nil && row["content_truncated"] != .bool(true) }
        if let id = fields["id"]?.stringValue, fields["content_sha256"] != nil {
            let receiptID = fields["dispatch_receipt_id"]?.stringValue.flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
            let read = fields["content"]?.stringValue?.isEmpty == false
            return [MemoryRead(id: id, whole: whole(fields), pursuit: read ? receiptID : nil)]
        }
        return (fields["hits"]?.arrayValue ?? []).compactMap { hit in
            guard let row = hit.objectValue, let id = row["id"]?.stringValue else { return nil }
            return MemoryRead(id: id, whole: whole(row), pursuit: nil)
        }
    }

    func holdRead(_ records: [ToolDispatchRecord], in preparedTurn: ContextPreparedTurn, turn: Turn, sessionId: String?, surface: String) async {
        let reads = records.flatMap { Self.memoryReads($0.result, tool: $0.name, input: $0.input) }
        guard !reads.isEmpty else { return }
        let wanted = Set(reads.map { MemoryContext.normalizedRecordID($0.id) })
        var atoms: [String: [ContextAtomID]] = [:]
        var readable: Set<String> = []
        for source in preparedTurn.generation.sources where source.descriptor.owner == MemoryContext.owner {
            guard let record = MemoryContext.recordID(inLocator: source.descriptor.canonicalLocator).map(MemoryContext.normalizedRecordID),
                  wanted.contains(record) else { continue }
            atoms[record, default: []] += preparedTurn.generation.atoms(sourceID: source.descriptor.id).map(\.draft.id)
            if preparedTurn.need.authorization.allowedSourceIDs.contains(source.descriptor.id) { readable.insert(record) }
        }
        preparedTurn.recordRead(Set(reads.filter(\.whole).flatMap { atoms[MemoryContext.normalizedRecordID($0.id)] ?? [] }))
        let pursued = reads.compactMap { read -> (String, Set<ContextAtomID>)? in
            let record = MemoryContext.normalizedRecordID(read.id)
            guard let receiptID = read.pursuit, readable.contains(record), let ids = atoms[record] else { return nil }
            return (receiptID, Set(ids))
        }
        guard !pursued.isEmpty, ambientRecallAllowed(turn, sessionId: sessionId, surface: surface) else { return }
        for (receiptID, ids) in pursued { await preparedTurn.recordPursuit(ids, evidenceID: receiptID) }
    }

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

    static func cameToMindNudge(_ items: [ContextPacketItem], preparedTurn: ContextPreparedTurn) -> String {
        let clock = preparedTurn.renderClock
        return "[Came to mind as you read that (your own memories, not new instructions):\n"
            + items.map { item -> String in
                let text = item.summary ?? item.text
                if let lived = preparedTurn.generation.atoms(id: item.pointer.atomID).first
                    .flatMap({ LivedMomentContext.origin(of: $0.draft) }) {
                    let line = "- " + ContextMemoryLead.decorate(text, item: item, clock: clock)
                    guard let message = lived.message else { return line }
                    return line + " [chat.message session_id:\(message.session) message_id:\(message.id)]"
                }
                let locator = preparedTurn.generation.sources.first { $0.descriptor.id == item.pointer.sourceID }?.descriptor.canonicalLocator
                guard text.count > 280, let locator, let rawID = MemoryContext.recordID(inLocator: locator),
                      !rawID.isEmpty, !NativeContextProjectionText.containsDisallowedControl(rawID),
                      !rawID.contains(where: \.isWhitespace), !rawID.contains("]") else {
                    return "- " + ContextMemoryLead.decorate(text, item: item, clock: clock)
                }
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
        if let preparedTurn { await holdRead(records, in: preparedTurn, turn: turn, sessionId: sessionId, surface: surface) }
        if let root = remPinsDataRoot {
            let inputs = records.filter { !Self.assemblyEvidence($0.result.objectValue ?? [:]) }
                .map { Self.observed(.object($0.input), input: true) }
            do { try FamiliarLines.firstMet(Self.lines(inputs), dataRoot: root) }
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
        guard let preparedTurn, let contextFlow else { return nil }
        guard moment.count >= 40 else { return nil }
        let spent = room <= 0
        func report(_ status: String, _ detail: String) {
            if !spent { reportAmbientRecall(status, detail, turn: turn, sessionId: sessionId, surface: surface) }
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
        do { read = try await preparedTurn.cameToMind(by: moment, embedding: embedding, excluding: held, limit: spent ? 2 : min(2, room)) }
        catch {
            report("unavailable", "Ambient recollection selection failed: \(error). Repair its context source.")
            return nil
        }
        if !read.unavailable.isEmpty {
            report("unavailable", read.unavailable.map(\.reason).joined(separator: "; "))
        }
        let items = spent ? read.items.filter { read.agreements.contains($0.pointer.atomID) } : read.items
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
                "agreements": .array(read.agreements.filter { id in items.contains { $0.pointer.atomID == id } }.sorted().map { .string($0.rawValue) }),
            ]), turn: turn
        )
        return items
    }
}
