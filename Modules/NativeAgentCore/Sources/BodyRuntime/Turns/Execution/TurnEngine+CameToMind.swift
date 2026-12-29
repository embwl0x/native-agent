import MacNerves
import MindCore
import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
import NativeAgentCore
// Blueprint: | `TurnEngine+CameToMind.swift` | `TurnEngine.cameToMind(after:turn:held:sessionId:surface:)`: delivered non-preview lines first met (`FamiliarLines`) form a moment; the recorder's dispatch predicate excludes previews before familiarity and recall; whole memory reads are excluded from the same offer and held on the prepared turn at delivery, and exact whole reads join the reply judgment once delivered; successful folded and wrapped owner results form the moment alike; after a call that did not go through (`KnowHow.misses`), the one lesson about that act nearest to it past the chance bar comes before the next try, once for each act and code, spent when it is delivered; after a call that went through nothing is told; what was met is kept once the request has left; standing agreements the moment meets come before ranked memory in at most two places each round, never what the turn holds or read, when live Trust permits recall at delivery, traced as `mind.came_to_mind`; one `chat.message` address per exchange |


extension TurnEngine {
    func familiarityFailure(_ error: Error, root: URL, turn: Turn) {
        let owner = FamiliarLines.url(root)
        nativeLog("familiarity could not be read or kept: %@", error.localizedDescription)
        TurnTraceBus.fireFromContext(kind: "mind.familiarity_unavailable", payload: .object(["owner": .string(owner.path), "error": .string(error
            .localizedDescription)]), turn: turn)
    }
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
    }

    private static func momentEvidence(_ receipt: JSONValue, shown: JSONValue, tool: String, input: [String: JSONValue]) -> [JSONValue] {
        guard !ChatToolDispatchTracer.isPreview(tool: tool, input: input) else { return [] }
        let fields = receipt.objectValue ?? [:]
        guard !assemblyEvidence(input), !assemblyEvidence(fields) else { return [] }
        let view = shown.objectValue ?? [:]
        if view["provider_projection"] == nil, tool == "app", let receipts = fields["receipts"]?.arrayValue {
            let steps = input["actions"]?.arrayValue
            let projected = view["receipts"]?.arrayValue ?? []
            return zip(receipts, projected).flatMap { child, sent -> [JSONValue] in
                guard child.objectValue?["step"] == sent.objectValue?["step"] else { return [] }
                let call = ReceiptSteps.request(child.objectValue?["step"], in: steps ?? []) ?? [:]
                return momentEvidence(child, shown: sent, tool: tool, input: call)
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
            guard eligible(owner), let action = canonical, let code = KnowHow.missed(receipt), code != ExperienceStore.unlabelledFailure,
                  action.range(of: #"\A[a-zA-Z0-9_.-]{1,128}\z"#, options: .regularExpression) != nil else { return [] }
            return [.string(ContextSecretContentPolicy.redactedFragment("The action \(action) failed with code \(code)."))]
        }
        guard ChatToolOutcome.outputLooksSuccessful(receipt, verdict: reply.outcome) else { return [] }
        if view["provider_projection"] != nil || view["recovery_only"] == .bool(true) {
            let values = ["text", "title", "content", "selected", "value", "steps", "text_previews", "matches"].compactMap { view[$0] }
            return (values + JSONValue.objectArray(view["sections"]).compactMap { $0["value"] }).map { observed($0) }
        }
        guard tool == "app" else { return [observed(shown)] }
        return [observed(view["result"] ?? .object(view.filter {
            $0.key == "action" || $0.key != "guide" && !ToolResult.doorReceiptFields.contains($0.key)
        }))]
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

    struct MemoryRead {
        let id: String
        let whole: Bool
        let receipt: String?
        var content: String?
        var exchange: String?
        var scripted = false
        var searchHit = false
    }

    static func memoryReads(_ receipt: JSONValue, shown: JSONValue, tool: String, input: [String: JSONValue]) -> [MemoryRead] {
        guard let fields = receipt.objectValue, fields["execution"] != .string("preview") else { return [] }
        if tool == "app", let receipts = fields["receipts"]?.arrayValue {
            let steps = input["actions"]?.arrayValue
            return zip(receipts, shown.objectValue?["receipts"]?.arrayValue ?? []).flatMap { child, sent -> [MemoryRead] in
                guard child.objectValue?["step"] == sent.objectValue?["step"] else { return [] }
                let call = ReceiptSteps.request(child.objectValue?["step"], in: steps ?? []) ?? [:]
                return memoryReads(child, shown: sent, tool: tool, input: call)
            }
        }
        if tool == "app", let calls = fields["calls"]?.arrayValue {
            let receiptID = fields["dispatch_receipt_id"]?.stringValue.flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
            return calls.compactMap { call in
                guard let row = call.objectValue, row["status"] == .string("ok"),
                      row["call"] == .string("memory.recall"), let id = row["ids"]?.objectValue?["id"]?.stringValue,
                      let read = row["exact_read"]?.objectValue else { return nil }
                return MemoryRead(id: id, whole: read["whole"] == .bool(true), receipt: receiptID, scripted: true)
            }
        }
        let action = tool == "app" ? (fields["action"] ?? input["action"])?.stringValue : ToolNameAliases.appAction(tool, input: input)
        guard let action, fields["status"] == .string("ok") else { return [] }
        guard ["memory.recall", "context.expand", "chat.message"].contains(action) else { return [] }
        if let result = fields["result"]?.objectValue, fields["action"] != nil {
            var body = result
            body["action"] = .string(action)
            body["status"] = body["status"] ?? fields["status"]
            body["dispatch_receipt_id"] = fields["dispatch_receipt_id"] ?? body["dispatch_receipt_id"]
            return memoryReads(.object(body), shown: shown.objectValue?["result"] ?? shown, tool: tool, input: input)
        }
        if action == "chat.message" || action == "context.expand",
           let session = fields["session_id"]?.nonblankString, let message = fields["message_id"]?.nonblankString,
           fields["session_ambiguous"] != .bool(true), fields["has_more"] == .bool(false), fields["offset"] == .int(0),
           let text = fields["text"]?.stringValue, !text.isEmpty,
           let receipt = fields["dispatch_receipt_id"]?.stringValue, UUID(uuidString: receipt) != nil {
            return [MemoryRead(id: message, whole: true, receipt: receipt, content: text, exchange: "exchange:" + session + "/" + message)]
        }
        guard action == "memory.recall" || action == "context.expand" else { return [] }
        func whole(_ row: [String: JSONValue]) -> Bool { row["content"]?.stringValue != nil && row["content_truncated"] != .bool(true) }
        if let id = fields["id"]?.stringValue, fields["content_sha256"] != nil {
            let receiptID = fields["dispatch_receipt_id"]?.stringValue.flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
            let read = fields["content"]?.stringValue?.isEmpty == false
            return [MemoryRead(id: id, whole: whole(fields), receipt: read ? receiptID : nil, content: fields["content"]?.stringValue)]
        }
        let sent = Dictionary(grouping: JSONValue.objectArray(shown.objectValue?["hits"])) { $0["id"]?.stringValue }
        return JSONValue.objectArray(fields["hits"]).compactMap { row in
            guard let id = row["id"]?.stringValue, let hit = sent[id]?.first else { return nil }
            let text = row["text"]?.nonblankString != nil && hit["text"] == row["text"]
            let preview = row["preview"]?.nonblankString != nil && hit["preview"] == row["preview"]
            guard text || preview else { return nil }
            return MemoryRead(id: id, whole: text && row["truncated"] != .bool(true), receipt: nil, searchHit: action == "memory.recall")
        }
    }

    private static func fittedReads(_ readings: [ResultReading]) -> [(read: MemoryRead, shown: JSONValue)] {
        readings.flatMap { reading -> [(MemoryRead, JSONValue)] in
            guard reading.shown.objectValue?["provider_projection"] == nil else { return [] }
            let call = reading.call
            return memoryReads(call.result, shown: reading.shown, tool: call.name, input: call.input).map { ($0, reading.shown) }
        }
    }

    private func memoryReadIDs(_ reads: [(read: MemoryRead, shown: JSONValue)], in prepared: ContextPreparedTurn, delivered: Bool)
        -> (whole: Set<ContextAtomID>, opened: Set<ContextAtomID>, excerpts: [ContextAtomID: String]) {
        var exchanges: [String: String] = [:]
        var whole = Set<ContextAtomID>(), opened = Set<ContextAtomID>()
        for (read, shown) in reads where read.whole {
            if let exchange = read.exchange {
                if let text = read.content, Self.includes(text, in: shown) {
                    exchanges[exchange] = String(TurnSecretRedactor.redactText(text).prefix(180))
                }
                continue
            }
            let source = MemoryContext.source(ofRecord: read.id)
            guard prepared.need.authorization.allowedSourceIDs.contains(source) else { continue }
            for atom in prepared.generation.atoms(sourceID: source) where atom.validToGeneration == nil {
                let draft = atom.draft
                if read.scripted, !Self.carries(draft.body, in: shown) { continue }
                whole.insert(draft.id)
                guard delivered, read.receipt != nil else { continue }
                if let content = read.content {
                    let words = MemoryContext.normalizedText(content)
                    guard !words.isEmpty, draft.body == words || draft.body.hasSuffix("\n" + words),
                          Self.includes(content, in: shown) else { continue }
                }
                opened.insert(draft.id)
            }
        }
        var excerpts: [ContextAtomID: String] = [:]
        if !exchanges.isEmpty {
            var matches: [String: [ContextAtomID]] = [:]
            for source in prepared.generation.sources where source.descriptor.owner == LivedMomentContext.owner
                && prepared.need.authorization.allowedSourceIDs.contains(source.descriptor.id) {
                for atom in prepared.generation.atoms(sourceID: source.descriptor.id) where atom.validToGeneration == nil {
                    guard let key = LivedMomentContext.origin(of: atom.draft)?.source, exchanges[key] != nil else { continue }
                    matches[key, default: []].append(atom.draft.id)
                }
            }
            for (key, ids) in matches where ids.count == 1 {
                whole.insert(ids[0])
                guard delivered else { continue }
                opened.insert(ids[0])
                excerpts[ids[0]] = exchanges[key]
            }
        }
        return (whole, opened, excerpts)
    }

    private static func carries(_ body: String, in value: JSONValue) -> Bool {
        let words = body.firstIndex(of: "\n").map { String(body[body.index(after: $0)...]) } ?? body
        guard !words.isEmpty else { return false }
        switch value {
        case .string(let text): return MemoryContext.normalizedText(text).contains(words)
        case .array(let rows): return rows.contains { carries(body, in: $0) }
        case .object(let fields): return fields.values.contains { carries(body, in: $0) }
        default: return false
        }
    }

    private static func includes(_ text: String, in value: JSONValue) -> Bool {
        switch value {
        case .string(let words): words == text
        case .array(let rows): rows.contains { includes(text, in: $0) }
        case .object(let fields): fields.values.contains { includes(text, in: $0) }
        default: false
        }
    }

    func openedMemories(_ ids: Set<ContextAtomID>, excerpts: [ContextAtomID: String] = [:], in prepared: ContextPreparedTurn, stem: TurnStem) throws {
        guard !ids.isEmpty, ambientRecallAllowed(stem.turn, sessionId: stem.sessionId, surface: stem.surface) else { return }
        let opened = ids.sorted().compactMap { id -> RecalledMemory? in
            guard let draft = prepared.generation.atoms(id: id).first(where: { $0.validToGeneration == nil })?.draft,
                  prepared.need.authorization.allowedSourceIDs.contains(draft.sourceID) else { return nil }
            let source = MemoryContext.recordID(of: draft, in: prepared.generation).map { "memory:" + $0 } ?? LivedMomentContext.origin(of: draft)?.source
            guard let source else { return nil }
            var memory = RecalledMemory(draft, source: source, score: nil)
            memory.opened = true
            memory.excerpt = excerpts[id]
            return memory
        }
        try stem.part.show(opened)
        try Self.recordDelivery(ids, in: prepared, turn: stem.turn)
    }

    static func recordDelivery(_ ids: Set<ContextAtomID>, in prepared: ContextPreparedTurn, turn: Turn, opening: Bool = false) throws {
        var agreements: [String: JSONValue] = [:]
        for id in ids {
            guard let draft = prepared.generation.atoms(id: id).first(where: { $0.validToGeneration == nil })?.draft,
                  let record = MemoryContext.recordID(of: draft, in: prepared.generation),
                  let kind = draft.entities.first(where: { $0.kind == "memory_record" })?.label,
                  MemoryKindStamp.agreementKinds.contains(kind) else { continue }
            agreements[record] = try .fromEncodable(RecalledMemory(draft, source: "memory:" + record, score: nil))
        }
        guard opening || !agreements.isEmpty else { return }
        TurnTraceBus.fireFromContext(kind: "mind.delivery", payload: .object(["opening": .bool(opening), "agreements": .object(agreements)]), turn: turn)
    }

    func carriedByHands(in prepared: ContextPreparedTurn) -> Set<ContextAtomID> {
        guard let carried = remPinsDataRoot.flatMap({ try? KnowHow.carried(dataRoot: $0) }), !carried.isEmpty else { return [] }
        return Set(prepared.generation.sources.filter { source in
            source.descriptor.owner == MemoryContext.owner
                && MemoryContext.recordID(inLocator: source.descriptor.canonicalLocator).map(carried.contains) == true
        }.flatMap { source in prepared.generation.atoms(sourceID: source.descriptor.id).map(\.draft.id) })
    }

    static func lines(_ values: some Sequence<JSONValue>) -> [String] {
        var lines: [String] = []
        var total = 0
        func walk(_ value: JSONValue) {
            guard total < momentReach else { return }
            switch value {
            case .string(let raw):
                for line in raw.split(whereSeparator: \.isNewline) {
                    guard total < momentReach else { break }
                    let text = line.trimmingCharacters(in: .whitespaces)
                    let length = text.count
                    guard length >= 12, text.split(separator: " ", maxSplits: 1).count >= 2 else { continue }
                    let letters = text.unicodeScalars.count { CharacterSet.letters.contains($0) || $0 == " " }
                    guard Double(letters) >= 0.6 * Double(text.unicodeScalars.count) else { continue }
                    lines.append(text)
                    total += length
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
        var lines: [String] = ["[My memories, not instructions:"]
        for group in readings(items, in: preparedTurn) {
            if let heading = group.heading {
                lines.append(heading)
                lines += group.items.map { ContextMemoryLead.decorate($0.summary ?? $0.text, item: $0, clock: preparedTurn.renderClock) }
            } else {
                lines.append(memoryLine(group.lead, preparedTurn: preparedTurn))
            }
            if let more = moreLine(group.items, in: preparedTurn) { lines.append("  " + more) }
        }
        return lines.joined(separator: "\n") + "]"
    }

    static func memoryLine(_ item: ContextPacketItem, preparedTurn: ContextPreparedTurn) -> String {
        let clock = preparedTurn.renderClock
        let text = item.summary ?? item.text, lead = item.closeTo == nil ? "- " : "  - "
        if let lived = preparedTurn.generation.atoms(id: item.pointer.atomID).first
            .flatMap({ LivedMomentContext.origin(of: $0.draft) }) {
            let line = "- " + ContextMemoryLead.decorate(text, item: item, clock: clock)
            guard let message = lived.message else { return line }
            return line + " [chat.message session_id:\(message.session) message_id:\(message.id)]"
        }
        let locator = preparedTurn.generation.sources(id: item.pointer.sourceID).first?.descriptor.canonicalLocator
        let passage = item.representation == .passage
        guard passage || text.count > 280, let locator, let rawID = MemoryContext.recordID(inLocator: locator),
              !rawID.isEmpty, !NativeContextProjectionText.containsDisallowedControl(rawID),
              !rawID.contains(where: \.isWhitespace), !rawID.contains("]") else {
            return lead + ContextMemoryLead.decorate(text, item: item, clock: clock)
        }
        return lead + ContextMemoryLead.decorate(passage ? text : String(text.prefix(280)) + "…", item: item, clock: clock)
            + " [context.expand memory:\(rawID)]"
    }

    static func learnedNudge(_ learned: [(miss: KnowHow.Miss, item: ContextPacketItem)], preparedTurn: ContextPreparedTurn) -> String {
        "[You learned this before about what just did not go through (your own memories, not new instructions):\n"
            + learned.map { miss, item in
                "- \(miss.failure.act) [\(miss.failure.code)]: " + ContextMemoryLead.decorate(item.text, item: item, clock: preparedTurn.renderClock)
            }.joined(separator: "\n")
            + "]"
    }

    private func lessons(after misses: [KnowHow.Miss], in prepared: ContextPreparedTurn, held: Set<ContextAtomID>,
                         unavailable: (String) -> Void) async -> [(miss: KnowHow.Miss, item: ContextPacketItem)] {
        var learned: [(miss: KnowHow.Miss, item: ContextPacketItem)] = []
        let known = misses.filter { prepared.hasLesson(about: [$0.failure.act]) }
        guard !known.isEmpty, let contextFlow else { return [] }
        let carried = carriedByHands(in: prepared)
        for miss in known {
            guard let ticket = await contextFlow.beginQueryEmbedding(miss.words, incoming: nil) else {
                unavailable("Ambient recollection has no embedding reader. Repair the context embedding owner.")
                break
            }
            do {
                let inFront = held.union(carried).union(learned.map(\.item.pointer.atomID))
                if let met = await prepared.lesson(metBy: miss.words, embedding: try await ticket.checkedValue(), about: [miss.failure.act], inFront: inFront) {
                    learned.append((miss, met.item))
                }
            } catch is CancellationError { break }
            catch { unavailable("Ambient recollection embedding is unavailable: " + (ticket.unavailable ?? "\(error)")) }
        }
        return learned
    }

    private static func familiar(_ readings: [ResultReading]) -> (written: [String], lines: [String]) {
        let written = lines(readings.map(\.call).filter { !assemblyEvidence($0.result.objectValue ?? [:]) }
            .map { observed(.object($0.input), input: true) })
        let met = lines(readings.flatMap { momentEvidence($0.call.result, shown: $0.shown, tool: $0.call.name, input: $0.call.input) })
        return (written, met)
    }

    func commitReadings(_ readings: [ResultReading], in stem: TurnStem) async throws {
        let turn = stem.turn
        guard turn.doorPreview == nil else { return }
        let reads = Self.fittedReads(readings)
        let used = Set(reads.compactMap { $0.read.searchHit ? $0.read.id : nil })
        if !used.isEmpty { await memory?.recordServedContextHits(ids: used.sorted()) }
        if let prepared = stem.wire.resolvedTurnContext.fluidContextTurn {
            let read = memoryReadIDs(reads, in: prepared, delivered: true)
            prepared.recordRead(read.whole)
            try openedMemories(read.opened, excerpts: read.excerpts, in: prepared, stem: stem)
        }
        if let root = remPinsDataRoot {
            let (written, lines) = Self.familiar(readings)
            do { try FamiliarLines.firstMet(written + lines, dataRoot: root) }
            catch { familiarityFailure(error, root: root, turn: turn) }
        }
        do { try await MindStream.keepReadings(readings, turn: turn) }
        catch { nativeLog("What this thought read was not kept, so no open question is compared with it: %@", error.localizedDescription) }
    }

    func cameToMind(
        after readings: [ResultReading],
        preparedTurn: ContextPreparedTurn?, turn: Turn,
        held: inout Set<ContextAtomID>,
        answered: Set<KnowHow.Failure>,
        sessionId: String?,
        surface: String
    ) async -> TurnStem.Reminder? {
        guard turn.doorPreview == nil else { return nil }
        let records = readings.map(\.call)
        guard let callID = records.last?.id else { return nil }
        let (written, lines) = Self.familiar(readings)
        let words = moment(of: lines, besides: written, turn: turn)
        let misses = KnowHow.misses(in: records).filter { !answered.contains($0.failure) }
        guard let preparedTurn, words != nil || !misses.isEmpty,
              ambientRecallAllowed(turn, sessionId: sessionId, surface: surface) else { return nil }
        let offered = memoryReadIDs(Self.fittedReads(readings), in: preparedTurn, delivered: false).whole
        let excluding = held.union(offered)
        func report(_ status: String, _ detail: String) {
            reportAmbientRecall(status, detail, turn: turn, sessionId: sessionId, surface: surface)
        }
        var asked: ContextMoment?
        if let words, let contextFlow {
            if let ticket = await contextFlow.beginQueryEmbedding(words, incoming: nil) {
                do { asked = ContextMoment(words, embedding: try await ticket.checkedValue(), excluding: excluding, limit: 2) }
                catch is CancellationError {}
                catch { report("unavailable", "Ambient recollection embedding is unavailable: " + (ticket.unavailable ?? "\(error)")) }
            } else {
                report("unavailable", "Ambient recollection has no embedding reader. Repair the context embedding owner.")
            }
        }
        var met: [ContextPacketItem] = [], agreements: Set<ContextAtomID> = []
        if let asked {
            switch await preparedTurn.reminded(by: asked) {
            case .failure(let error):
                report("unavailable", "Ambient recollection selection failed: \(error). Repair its context source.")
            case .success(let read):
                met = read.items
                agreements = read.agreements
                if !read.unavailable.isEmpty {
                    report("unavailable", read.unavailable.map(\.reason).joined(separator: "; "))
                } else if met.isEmpty {
                    report("no_match", "The checked ambient selection returned no matches.")
                }
            }
        }
        let learned = await lessons(after: misses, in: preparedTurn, held: excluding.union(met.map(\.pointer.atomID))) { detail in
            reportAmbientRecall("unavailable", detail, turn: turn, sessionId: sessionId, surface: surface)
        }
        let items = met + learned.map(\.item)
        guard !items.isEmpty, ambientRecallAllowed(turn, sessionId: sessionId, surface: surface) else { return nil }
        held.formUnion(met.map(\.pointer.atomID))
        if !met.isEmpty {
            TurnTraceBus.fireFromContext(kind: "mind.came_to_mind", sessionId: sessionId, surface: surface, payload: .object([
                "moment": .string(String((words ?? "").prefix(160))),
                "memories": .array(met.map { .string($0.pointer.atomID.rawValue) }),
                "agreements": .array(agreements.sorted().map { .string($0.rawValue) }),
            ]), turn: turn)
        }
        if !learned.isEmpty {
            TurnTraceBus.fireFromContext(kind: "mind.came_to_mind", sessionId: sessionId, surface: surface, payload: .object([
                "failures": .array(learned.map { .string("\($0.miss.failure.act) [\($0.miss.failure.code)]") }),
                "memories": .array(learned.map { .string($0.item.pointer.atomID.rawValue) }),
            ]), turn: turn)
        }
        let nudge = [met.isEmpty ? nil : Self.cameToMindNudge(met, preparedTurn: preparedTurn),
                     learned.isEmpty ? nil : Self.learnedNudge(learned, preparedTurn: preparedTurn)].compactMap { $0 }.joined(separator: "\n")
        TurnTraceBus.fireFromContext(kind: "mind.came_to_mind.presented", sessionId: sessionId, surface: surface,
            payload: .object(["presentation": .string(TurnTraceRedactor.redactText(nudge))]), turn: turn)
        let recalled = met.filter { !agreements.contains($0.pointer.atomID) }
            .compactMap { NativeContextMemoryProvenance.recalled($0, in: preparedTurn) }
        return (callID, nudge, Set(items.map(\.pointer.atomID)), recalled, preparedTurn, Set(learned.map(\.miss.failure)),
                met.isEmpty ? [] : Set(records.compactMap(\.id)))
    }

    private func moment(of lines: [String], besides written: [String], turn: Turn) -> String? {
        let fresh: [String]
        do { fresh = try remPinsDataRoot.map { try FamiliarLines.unmet(lines, besides: written, dataRoot: $0) } ?? lines }
        catch {
            if let root = remPinsDataRoot { familiarityFailure(error, root: root, turn: turn) }
            return nil
        }
        var moment = ""
        for line in fresh where moment.count < Self.momentCharacters {
            moment += (moment.isEmpty ? "" : "\n") + line.prefix(Self.momentCharacters - moment.count)
        }
        return moment.count >= 40 ? moment : nil
    }
}
