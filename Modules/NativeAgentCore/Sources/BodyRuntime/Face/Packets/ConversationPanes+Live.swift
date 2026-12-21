import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Live.swift` | A pane drawn again: its reads read once through the calling turn, its face recomputed on CPU when a control changes its input or the live feeder tells it (a read's answer, a read going stale, the pane back in sight) (`{controls, reads, now}`, prepared and masked once, its masked reads the only source its compositions bind from; a read's age is stamped only when it draws), a face that fails shown as that failure, an accepted user's move published even when it draws the same, and what the pane is doing in words, where it shows left to the window's one presentation, and why Keep is unavailable when it is |

extension ConversationPanes {
    static func firstReads(_ reads: [String: LiveFaces.Read], turn: Turn, door: Door?) async throws -> [String: LiveFaces.Outcome] {
        guard !reads.isEmpty else { return [:] }
        guard let door else {
            throw PartCallError(code: "door_unavailable", message: "This call has no turn door to read through; nothing was shown.")
        }
        for (name, read) in reads.sorted(by: { $0.key < $1.key }) {
            let action = try AppActionBinding.action(input: read.call.input, turn: turn)
            guard action?.read == true else {
                throw Refused(failure: PartCallError(code: "not_a_read", message: action == nil
                    ? "\(name) names \(read.action), which is no door action. Nothing was shown."
                    : "\(name) names \(read.action), which can change something; a pane reads only read-only door actions. Nothing was shown."),
                    path: "args.reads.\(name).action")
            }
        }
        var results: [String: LiveFaces.Outcome] = [:]
        for (name, read) in reads.sorted(by: { $0.key < $1.key }) {
            results[name] = await LiveFaces.Outcome.reading(read, through: door).after(nil)
        }
        return results
    }

    struct Projection: Sendable {
        let face: JSONValue
        let reads: PartFace.Value?
    }

    static func projected(_ pane: Pane, tools: ToolsFacade) async -> Result<Projection, PartCallError> {
        let prepared: NativeAgentSecretRedactor.FaceInput
        do { prepared = try await Parts(root: tools.dataRoot).prepareFace(id: pane.id, input: input(pane)) }
        catch { return .failure(.init(code: error is CancellationError ? "cancelled" : "input_limit", message: error.localizedDescription)) }
        let reads = prepared.value.objectValue?["reads"].map(PartFace.Value.init)
        switch pane.face {
        case .fixed(let face): return .success(Projection(face: applying(pane.controls, to: face), reads: reads))
        case .code(let code):
            switch await tools.paneFace(id: pane.id, source: livePartCode(code), input: prepared) {
            case .success(let face): return .success(Projection(face: face, reads: reads))
            case .failure(let error): return .failure(error)
            }
        }
    }

    static func input(_ pane: Pane) -> JSONValue {
        let now = Date()
        return .object(["controls": .object(pane.controls), "reads": LiveFaces.Outcome.json(pane.results, reads: pane.reads, at: now,
                                                                                               beside: .object(pane.controls)),
                        "now": .string(LiveFaces.stamp(now))])
    }

    static func basis(_ pane: Pane) -> JSONValue {
        .object(["controls": .object(pane.controls), "reads": LiveFaces.Outcome.json(pane.results, reads: pane.reads, at: Date(), aged: false)])
    }

    static func packet(_ face: JSONValue, keys: JSONValue?) -> JSONValue {
        var packet: [String: JSONValue] = ["face": face]
        if let keys { packet["keys"] = keys }
        return .object(packet)
    }

    static func applying(_ controls: [String: JSONValue], to face: JSONValue) -> JSONValue {
        var packet: JSONValue = .object(["face": face])
        for (key, value) in controls.sorted(by: { $0.key < $1.key }) {
            if let set = setting(packet, row: key, to: value) { packet = set }
            else if let values = value.objectValue { packet = filling(packet, form: key, with: values) }
        }
        return packet.objectValue?["face"] ?? face
    }

    static func failed(_ message: String) -> JSONValue {
        .object(["face": .object(["sections": .array([.object(["id": .string("face-failed"), "rows": .array([.object([
            "id": .string("face-failed"), "title": .string("This pane's face failed"), "detail": .string(message),
            "tone": .string("failed")])])])])])])
    }

    func serve(_ pane: Pane) async {
        let page = pane.key
        let reads = pane.quiet ? Self.quieted(pane.reads) : pane.reads
        guard !reads.isEmpty else {
            await live.withdraw(page: page)
            return
        }
        let instanceID = pane.instanceID
        await live.serve(page: page, reads: reads, results: pane.results) { [weak self] results in
            await self?.answered(key: page, instanceID: instanceID, results: results)
        }
    }

    func answered(key: String, instanceID: UUID, results: [String: LiveFaces.Outcome]) async {
        guard var pane = held[key], pane.instanceID == instanceID else { return }
        pane.results = results
        pane.drawnFrom = nil
        held[key] = pane
        await recompute(key)
    }

    @discardableResult
    func recompute(_ key: String, moved: Bool = false) async -> PartFace? {
        if let fed = await live.results(page: key), var confirmed = held[key] {
            for (name, outcome) in fed where confirmed.results[name]?.same(as: outcome) == true { confirmed.results[name] = outcome }
            held[key] = confirmed
        }
        guard let pane = held[key] else { return nil }
        let basis = Self.basis(pane)
        if basis != pane.drawnFrom {
            let gate = gates[key] ?? LatestRead()
            gates[key] = gate
            let tools = self.tools
            _ = await gate.read({ await Self.projected(pane, tools: tools) }, publish: { result in
                guard var current = held[key], current.instanceID == pane.instanceID else { return }
                switch result {
                case .success(let projection):
                    current.packet = Self.packet(projection.face, keys: current.keys)
                    current.faceReads = projection.reads
                    current.failure = nil
                    do { _ = try Self.drawn(current) } catch {
                        current.failure = Self.refusal(error).failure.message
                        current.packet = Self.failed(current.failure ?? "")
                    }
                case .failure(let error):
                    current.failure = error.message
                    current.packet = Self.failed(error.message)
                }
                current.drawnFrom = basis
                held[key] = current
            })
        }
        guard let current = held[key], current.instanceID == pane.instanceID else { return nil }
        await publish(key, moved: moved)
        guard current.shown == pane.shown else { return nil }
        return try? Self.drawn(current)
    }

    static func words(_ pane: Pane, _ drawn: PartFace) -> String {
        let redraws: String
        if case .code = pane.face { redraws = ", and its face(input) draws again from them and from its reads' answers" }
        else if !pane.reads.isEmpty { redraws = ", and its compositions' binds draw again from its reads' answers" } else { redraws = "" }
        var words = "This conversation holds the pane \u{201C}\(pane.title)\u{201D} (\(pane.id)). Controls the user moves are kept "
            + "in it without waking you" + redraws
            + (sends(pane) ? ". The app already draws a Send button beside Keep and Close. It sends the current values here. Leave Send out of the face"
                : ". The app draws no Send button because the pane holds no control or ask")
            + (unkept(pane).map { "; Keep is drawn unavailable, since " + $0.why } ?? "; Keep saves it as a page of your own")
            + ". pane.look shows you it as drawn, "
            + "and pane.set moves its controls as the user's hand would. It reads now"
            + ((drawn.columns ?? 1) > 1 ? " (its sections sit in \(drawn.columns ?? 1) columns where the pane is wide enough, one column where it is not)" : "")
            + ":\n" + drawn.text()
        if let failure = pane.failure {
            words += "\nIts face failed when it last drew: \(failure) The pane shows that failure in place of its face until it draws again."
        }
        if !pane.reads.isEmpty {
            words += "\nIt is live only while the user has it on screen; nothing reads while it is out of sight, so from a conversation the user does not have open its reads stay at their first answer. Its reads:"
            for (name, read) in pane.reads.sorted(by: { $0.key < $1.key }) {
                let lapsed = pane.results[name].map { $0.error == nil && $0.stale(every: read.every, at: Date()) } == true
                words += "\n- \(name): \(read.said); " + (pane.results[name]?.said ?? "not read yet")
                    + (lapsed ? "; stale, with no good answer in 2.5 intervals" : "")
            }
        }
        if let asks = askWords(drawn) { words += "\n" + asks }
        return words
    }
}
