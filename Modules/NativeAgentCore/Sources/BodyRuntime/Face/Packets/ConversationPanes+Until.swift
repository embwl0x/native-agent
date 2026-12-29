import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Until.swift` | The answer that can end a view or settle a Desk question, and how long a view stays, checked once at admission: done (its line ends it, `ConversationPanes+Line`, and what it is when nothing was said), closed (the user's own word: it stays past its end until it is closed), or a deadline for this showing alone (duration or ISO time, cancelled on replacement or retirement), a closed one staying closed on a re-show; an ending finishes that showing (`finish`): its reads and levers stop, the answers it held and its `turn.record` reads read once more are drawn, and it is a still, its last; in its conversation it ends there, taken out that still is published as leaving, which the HUD lets go unless the user has hold of it; every `turn.record` read of a pane, resolved as the door resolves it, is bound to the showing turn (a re-show in a later turn rebinds it), hears its record's moves and is read once more when that turn ends (`turnEnded`), and a read naming another turn is refused |

extension ConversationPanes {
    struct Answer: Sendable {
        let value: JSONValue
        let verdict: String
        let facts: [String: JSONValue]
        let unknown: Set<String>

        var stands: Bool { verdict != "unknown" }

        init(_ value: JSONValue, reads: [String: JSONValue]) throws {
            let bad = PartCallError(code: "bad_question", message: "Return kit.fact(reads, name, test), kit.all(…) or kit.any(…) over the named reads.")
            guard let fields = value.objectValue, let verdict = fields["answer"]?.stringValue,
                  ["yes", "no", "unknown"].contains(verdict), let facts = fields["facts"]?.objectValue,
                  let pending = fields["unknown"]?.arrayValue else { throw bad }
            let unknown = Set(pending.compactMap(\.stringValue))
            guard unknown.count == pending.count, unknown.isSubset(of: reads.keys), unknown.isDisjoint(with: facts.keys),
                  (verdict == "unknown") == !unknown.isEmpty, !facts.isEmpty || !unknown.isEmpty else { throw bad }
            var safe: [String: JSONValue] = [:]
            for (name, fact) in facts {
                guard let read = reads[name]?.objectValue, read["error"] == nil, read["partial"] == nil, read["stale"] == .bool(false),
                      let value = read["value"], value != .null, let test = fact.objectValue?["is"]?.boolValue else { throw bad }
                var proof: [String: JSONValue] = ["is": .bool(test)]
                if let words = fact.objectValue?["words"] {
                    guard let line = words.stringValue else { throw bad }
                    proof["words"] = .string(TextClipping.ellipsized(TurnTraceRedactor.redactText(line), ViewLine.limit))
                }
                safe[name] = .object(proof)
            }
            if verdict != "unknown", !safe.values.contains(where: { $0.objectValue?["is"] == .bool(verdict == "yes") }) { throw bad }
            self.verdict = verdict
            self.facts = safe
            self.unknown = unknown
            self.value = .object(["answer": .string(verdict), "facts": .object(safe), "unknown": .array(unknown.sorted().map(JSONValue.string))])
        }
    }

    static func coded(_ source: String, id: String, input: NativeAgentSecretRedactor.FaceInput, tools: ToolsFacade,
                      watching: Bool = false) async throws -> Projection {
        let reads = input.value.objectValue?["reads"]
        let returned: JSONValue
        switch await tools.paneFace(id: id, source: faceCode(source), input: input) {
        case .failure(let error): throw error
        case .success(let value): returned = value
        }
        var fields = returned.objectValue
        let until = fields?.removeValue(forKey: "until") ?? (watching ? returned : nil)
        let answer = try until.map { try Answer($0, reads: reads?.objectValue ?? [:]) }
        return Projection(face: fields.map(JSONValue.object) ?? returned, reads: watching ? nil : reads.map(PartFace.Value.init), answer: answer)
    }

    enum Until: Sendable, Equatable {
        case done, closed, at(Date)

        var said: String {
            switch self {
            case .done: "done"
            case .closed: "closed"
            case .at(let end): "at " + LiveFaces.stamp(end)
            }
        }
    }

    static let untilTeaching = "until is \"done\" (left out, the same): the view ends when its line says done; \"closed\" for one the user "
        + "asked to see, which stays past its end until it is closed; or a future time like \"in 15 minutes\" or \"at <ISO time with offset>\", "
        + "for this showing only."

    static func admitUntil(verb: String, input: [String: JSONValue]) throws(PartCallError) -> Until? {
        guard let until = input["until"], until != .null else { return nil }
        let result: Until
        switch until {
        case .string("closed"): result = .closed
        case .string("done"), .string("turn"): result = .done
        default:
            let word = JSONValue.trimmedStringOrEmpty(until)
            let now = Date()
            let end = AppToolExecutor.relativeSeconds(word).map { now.addingTimeInterval($0) }
                ?? (word.hasPrefix("at ") ? NativeTimestampFormat.parseISO8601FractionalFirst(String(word.dropFirst(3))) : nil)
            guard let end, end > now, (try? SchedulerJobNormalizer.checkedEpoch(end.timeIntervalSince1970)) != nil else {
                throw PartCallError(code: "bad_until", message: untilTeaching + " Nothing was shown.")
            }
            result = .at(end)
        }
        let named = ["face", "code", "of"].contains { input[$0] != nil } || !JSONValue.trimmedStringOrEmpty(input["id"]).isEmpty
        guard verb == "show_pane", JSONValue.trimmedStringOrEmpty(input["value"]) == "face", input["close"]?.boolValue != true, named else {
            throw PartCallError(code: "until_without_face", message: "until goes with pane.show view:\"face\" and the pane it shows, "
                + "by its of, face or code or its id. " + untilTeaching + " Nothing was shown.")
        }
        return result
    }

    static func inherited(_ pane: Pane?) -> Until { pane?.until == .closed ? .closed : .done }

    func hold(_ pane: Pane) {
        if let prior = held[pane.key] {
            prior.expiry?.cancel()
            drawLast(prior)
        }
        gates[pane.key] = nil
        admitting[pane.key] = nil
        var pane = pane
        pane.expiry = nil
        held[pane.key] = pane
        remember(pane)
        listenForEnds()
    }

    func startExpiry(session: String, id: String, shown: String) {
        guard let pane = current(session, id), pane.showing.id == shown, case let .at(end) = pane.until, pane.expiry == nil else { return }
        let showing = pane.showing
        held[showing.key]?.expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
            catch { return }
            await self?.finish(showing, leaves: true)
        }
    }

    static func bound(_ reads: [String: LiveFaces.Read], to turn: Turn) throws -> [String: LiveFaces.Read] {
        var bound: [String: LiveFaces.Read] = [:]
        for (name, read) in reads {
            guard (try? AppActionBinding.binding(read.action, turn: turn))?.tool.lowercased() == TurnRecord.tool else {
                bound[name] = read
                continue
            }
            if let named = read.args["turn"], named.stringValue != turn.id {
                throw Refused(failure: PartCallError(code: "turn_record_other_turn", message: "A pane's turn.record read reads the turn "
                    + "that shows the pane; leave out turn. Nothing was shown."), path: "args.reads.\(name).args.turn")
            }
            var args = read.args
            args["turn"] = .string(turn.id)
            let heard = read.on + [TurnRecord.stepSignal].filter { !read.on.contains($0) }
            bound[name] = LiveFaces.Read(action: TurnRecord.action, args: args, on: heard, every: read.every)
        }
        return bound
    }

    static func untilWords(_ pane: Pane) -> String {
        let when: String
        switch pane.until {
        case .closed: return "\nIt is live until it is closed."
        case .done: when = "when its line says done"
        case .at(let end): when = "at " + LiveFaces.stamp(end)
        }
        let host = pane.showing.state.host
        return "\nIt ends " + when + (host == .card ? pane.until == .done ? ", once the user has read that in the card." : " and leaves the card."
            : host == nil ? " and stays as it last was." : (pane.showing.rowed ? " and goes back into the conversation" : " and its window leaves")
                + ", unless the user has hold of it or took it out.")
    }

    func listenForEnds() {
        let wanted = held.values.contains { $0.follows != nil && $0.showing.state.live }
        if wanted, endings == nil {
            let root = dataRoot.standardizedFileURL.path
            endings = NotificationCenter.default.addObserver(for: TurnRecord.Moved.self) { [weak self] message in
                guard message.ended, URL(fileURLWithPath: message.root).standardizedFileURL.path == root else { return }
                await self?.turnEnded(message.turn)
            }
        } else if !wanted, let token = endings {
            NotificationCenter.default.removeObserver(token)
            endings = nil
        }
    }

    func turnEnded(_ turn: String) async {
        for pane in held.values where pane.follows == turn && pane.showing.state.live {
            await rereadRecords(pane.showing)
            await recompute(pane.showing)
        }
        listenForEnds()
    }

    private func rereadRecords(_ showing: Showing) async {
        guard let pane = holding(showing) else { return }
        for (name, read) in pane.reads where TurnRecord.names(read.action) {
            let last = await LiveFaces.Outcome.reading(read, through: pageDoor)
            guard var current = holding(showing) else { return }
            current.results[name] = last.after(current.results[name])
            current.drawnFrom = nil
            gates[showing.key, default: LatestRead()].write { held[showing.key] = current }
        }
    }

    func finish(_ asked: Showing, leaves: Bool) async {
        guard let stood = holding(asked)?.showing, stood.state.live, change(stood, to: .finishing(stood.state.host)) != nil,
              var pane = holding(stood) else { return }
        let showing = pane.showing
        pane.expiry = nil
        held[showing.key] = pane
        await publish(showing, moved: true)
        let last = await live.withdraw(page: showing.key, owner: showing.id) ?? [:]
        guard var fed = holding(showing) else { return }
        fed.results.merge(last) { $1 }
        fed.drawnFrom = nil
        held[showing.key] = fed
        await rereadRecords(showing)
        if holding(showing) != nil { held[showing.key]?.leaving = leaves }
        await recompute(showing, moved: true)
        guard let done = holding(showing) else { return }
        if done.showing.state.host == nil || done.showing.state.host == .card { await end(done.showing) } else { held[showing.key] = drawLast(done) }
    }

    static func rebound(_ reads: [String: LiveFaces.Read], to turn: Turn) -> [String: LiveFaces.Read] {
        reads.mapValues { read in
            guard read.action == TurnRecord.action, read.args["turn"]?.stringValue != turn.id else { return read }
            var args = read.args
            args["turn"] = .string(turn.id)
            return LiveFaces.Read(action: read.action, args: args, on: read.on, every: read.every)
        }
    }
}
