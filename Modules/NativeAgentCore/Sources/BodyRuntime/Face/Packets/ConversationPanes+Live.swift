import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Live.swift` | A pane drawn again: its reads read once through the calling turn, its face recomputed on CPU when a control changes its input or the live feeder tells it (a read's answer, a read going stale, the pane back in sight) (`{controls, contents, reads, now}`, prepared and masked once, its masked reads the only source its compositions bind from; a read's age is stamped only when it draws), a face that fails standing as it last drew, with what was set in it and the break said beside what broke it (or alone when it never drew), and the same words and fields for every answer about it (`brokeWords`, `drewFields`), an accepted user's move published even when it draws the same, and what the pane is doing in words, where it shows left to the window's one presentation, and what a piece in Make is, or how the pane becomes one and why Keep is unavailable when it is |

extension ConversationPanes {
    func firstReads(_ reads: [String: LiveFaces.Read], turn: Turn, door: Door?) async throws -> [String: LiveFaces.Outcome] {
        guard !reads.isEmpty else { return [:] }
        guard let door else {
            throw PartCallError(code: "door_unavailable", message: "This call has no turn door to read through; nothing was shown.")
        }
        let ordered = reads.sorted { $0.key < $1.key }
        for (name, read) in ordered {
            if read.call.readsPlace { continue }
            let action = try AppActionBinding.action(input: read.call.input, turn: turn)
            guard action?.read == true else {
                throw Refused(failure: PartCallError(code: "not_a_read", message: action == nil
                    ? "\(name) names \(read.action), which is no door action. Nothing was shown."
                    : "\(name) names \(read.action), which can change something; a pane reads only read-only door actions. Nothing was shown."),
                    path: "args.reads.\(name).action")
            }
        }
        var results: [String: LiveFaces.Outcome] = [:]
        for (name, read) in ordered {
            results[name] = await read.answer(pages: pages, dataRoot: dataRoot, through: door).after(nil)
        }
        return results
    }

    struct Projection: Sendable {
        let face: JSONValue
        let reads: PartFace.Value?
        var owned: PartFace?
    }

    static func projected(_ pane: Pane, tools: ToolsFacade) async -> Result<Projection, PartCallError> {
        let prepared: NativeAgentSecretRedactor.FaceInput
        do { prepared = try await Parts(root: tools.dataRoot).prepareFace(id: pane.id, input: input(pane)) }
        catch { return .failure(.init(code: error is CancellationError ? "cancelled" : "input_limit", message: error.localizedDescription)) }
        let reads = prepared.value.objectValue?["reads"].map(PartFace.Value.init)
        switch pane.face {
        case .fixed: return .success(Projection(face: applying(pane.controls, to: whole(pane) ?? .null), reads: reads))
        case .subject:
            let answer = prepared.value.objectValue?["reads"]?.objectValue?[Subject.name]?.objectValue?["value"]
            let shape = composed(pane, answer: answer)
            return .success(Projection(face: shape.face, reads: reads, owned: shape.owned))
        case .code(let code):
            switch await tools.paneFace(id: pane.id, source: faceCode(code), input: prepared) {
            case .success(let face): return .success(Projection(face: face, reads: reads))
            case .failure(let error): return .failure(error)
            }
        }
    }

    static func still(_ face: PartFace) -> PartFace {
        face.stilled { NativeAgentSecretRedactor.isSecretName($0, use: .scriptInput) }
    }

    static func input(_ pane: Pane) -> JSONValue {
        let now = Date()
        let contents = pane.piece?.contents ?? .array([])
        return .object(["controls": .object(pane.controls), "contents": contents,
                        "reads": LiveFaces.Outcome.json(pane.results, reads: pane.reads, at: now,
                                                        beside: .array([.object(pane.controls), contents])),
                        "now": .string(LiveFaces.stamp(now))])
    }

    static func basis(_ pane: Pane) -> JSONValue {
        .object(["controls": .object(pane.controls), "contents": pane.piece?.contents ?? .array([]),
                 "reads": LiveFaces.Outcome.json(pane.results, reads: pane.reads, at: Date(), aged: false)])
    }

    static func packet(_ face: JSONValue, keys: JSONValue?) -> JSONValue {
        var packet: [String: JSONValue] = ["face": face]
        if let keys { packet["keys"] = keys }
        return .object(packet)
    }

    static func failed(_ message: String) -> JSONValue {
        .object(["face": .object(["sections": .array([.object(["id": .string("face-failed"), "rows": .array([.object([
            "id": .string("face-failed"), "title": .string("This pane's face failed"), "detail": .string(message),
            "tone": .string("failed")])])])])])])
    }

    static func broken(_ face: JSONValue, controls: [String: JSONValue], by moved: String?, saying message: String) -> JSONValue {
        let standing = applying(controls, to: face)
        guard case .object(var fields) = standing, case .array(var sections)? = fields["sections"] else { return standing }
        func holds(_ rows: JSONValue?, _ id: String) -> Bool {
            rows?.arrayValue?.contains { $0.objectValue?["id"] == .string(id) || holds($0.objectValue?["rows"], id) } == true
        }
        let place = moved.flatMap { id in
            sections.firstIndex { $0.objectValue?["block"]?.objectValue?["key"] == .string(id) || holds($0.objectValue?["rows"], id) }
        }
        var note: [String: JSONValue] = ["id": .string("face-failed"), "rows": .array([.object([
            "id": .string("face-failed"), "title": .string("This view broke"),
            "detail": .string(message + " What is set stands; the rest is as it last drew."), "tone": .string("failed")])])]
        if let columns = fields["columns"], columns != .null { note["span"] = columns }
        sections.insert(.object(note), at: place.map { $0 + 1 } ?? 0)
        fields["sections"] = .array(sections)
        return .object(fields)
    }

    static func brokeWords(_ pane: Pane) -> String? {
        guard let cause = pane.failure else { return nil }
        let place = pane.stood == nil ? " in place of its face" : ", beside its last good drawing,"
        let back = pane.stood == nil ? "." : ", or move the control back with pane.set."
        return "It broke when it last drew, at revision \(pane.showing.id): \(cause) What is set in it stands, and the view says so\(place) "
            + "until it draws again. Mend it with pane.show {view:\"face\", id:\"\(pane.id)\"} and a face or code that draws with these settings" + back
    }

    static func entry(_ pane: Pane) -> PaneEntry {
        var entry = PaneEntry(pane.id)
        entry.revision = pane.showing.id
        entry.drew = pane.failure == nil
        entry.broke = pane.failure.map { .init(cause: $0, mend: "pane.show {view:\"face\", id:\"\(pane.id)\"} with a face or code that draws") }
        return entry
    }

    func serve(_ pane: Pane) async {
        let showing = pane.showing
        guard holding(showing)?.showing.state.live == true else { return }
        if pane.reads.isEmpty { await live.withdraw(page: showing.key) } else {
            await live.serve(page: showing.key, owner: showing.id, reads: pane.reads, results: pane.results) { [weak self] update in
                await self?.answered(showing, update)
            }
        }
        guard holding(showing)?.showing.state.live != true else { return }
        await live.withdraw(page: showing.key, owner: showing.id)
        if let newer = held[showing.key], newer.showing.id != showing.id { await serve(newer) }
    }

    func answered(_ showing: Showing, _ update: LiveFaces.Update) async {
        guard var pane = holding(showing), pane.showing.state.live else { return }
        if case .answer(let name, let answer, let redraw) = update {
            guard pane.reads[name] != nil else { return }
            let prior = pane.results[name]
            if let prior, prior.checked > answer.checked { return }
            if !redraw, prior?.same(as: answer) == true {
                held[showing.key]?.results[name] = answer
                return
            }
            pane.results[name] = answer
        }
        pane.drawnFrom = nil
        held[showing.key] = pane
        await recompute(showing)
    }

    @discardableResult
    func recompute(_ showing: Showing, moved: Bool = false) async -> PartFace? {
        let key = showing.key
        guard let pane = holding(showing) else { return nil }
        let basis = Self.basis(pane)
        if basis != pane.drawnFrom {
            let gate = gates[key] ?? LatestRead()
            gates[key] = gate
            gate.write { held[key]?.drawnFrom = nil }
            let tools = self.tools
            _ = await gate.read({ await Self.projected(pane, tools: tools) }, publish: { result in
                guard var current = holding(showing) else { return }
                current.take(result, from: basis)
                held[key] = current
            })
        }
        await publish(showing, moved: moved)
        if let pane = holding(showing), pane.drawnFrom != nil, let told = pane.told {
            held[key]?.told = nil
            await heard(showing, line: told.line, sentBack: told.sentBack)
        }
        return holding(showing).flatMap { try? Self.drawn($0) }
    }

    static func words(_ pane: Pane, _ drawn: PartFace) -> String {
        var words = pane.title == pane.id ? pane.id : "\(pane.title) (\(pane.id))"
        if sends(pane, face: drawn) { words += " · Send brings the values here" }
        words += " · " + keepWords(pane)
        if let columns = drawn.columns, columns > 1 { words += " · \(columns) columns where they fit" }
        words += "\n" + drawn.text()
        words += "\n" + lineWords(pane, drawn)
        if let broke = brokeWords(pane) { words += "\n" + broke }
        if !pane.reads.isEmpty {
            words += "\nReads while visible or on the card"
            for (name, read) in pane.reads.sorted(by: { $0.key < $1.key }) {
                let lapsed = pane.results[name].map { $0.error == nil && $0.stale(every: read.every, at: Date()) } == true
                words += "\n- \(name): \(read.said); " + (pane.results[name]?.said ?? "not read yet")
                    + (lapsed ? "; stale, with no good answer in 2.5 intervals" : "")
            }
        }
        for said in [askWords(drawn), aboutWords(drawn)] { if let said { words += "\n" + said } }
        return words
    }
}

extension ConversationPanes.Pane {
    func drawing(_ projection: ConversationPanes.Projection, from basis: JSONValue? = nil) -> Self {
        var pane = self
        pane.packet = ConversationPanes.packet(projection.face, keys: keys)
        pane.faceReads = projection.reads
        pane.owned = projection.owned
        pane.drawnFrom = basis ?? ConversationPanes.basis(pane)
        pane.failure = nil
        pane.stood = projection
        return pane
    }

    mutating func take(_ result: Result<ConversationPanes.Projection, PartCallError>, from basis: JSONValue) {
        switch result {
        case .success(let projection):
            let next = drawing(projection, from: basis)
            do {
                _ = try ConversationPanes.drawn(next)
                self = next
            } catch { fail(ConversationPanes.refusal(error).failure.message) }
        case .failure(let error): fail(error.message)
        }
        drawnFrom = basis
    }

    private mutating func fail(_ message: String) {
        failure = message
        owned = nil
        if let stood {
            packet = ConversationPanes.packet(ConversationPanes.broken(stood.face, controls: controls, by: moved, saying: message), keys: keys)
            faceReads = stood.reads
            if (try? ConversationPanes.drawn(self)) != nil { return }
        }
        stood = nil
        packet = ConversationPanes.failed(message)
    }
}
