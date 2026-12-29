import Dispatch
import SenseCore
import Synchronization
import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `TurnProgram.swift` | Hold the installed turn program, step, replay and repair it within its bounds |

struct TurnProgram {
    static let id = "turn"

    let dataRoot: URL
    let surface: String
    private let askID: String
    let deadlines: OperationDeadlines
    let stop: URL?
    let context: LazyContextBox
    private(set) var log: [JSONValue]
    private var opening: Opening?
    var system: SystemPromptSegments? { opening?.system }
    var openingBody: JSONValue? { opening?.body }
    var offeredTools: [String]? { opening?.tools }
    private(set) var afterTurn = false
    private(set) var quietReflection: String?
    private(set) var answered = ""
    private(set) var uncertain: [StartedCall] = []
    private(set) var heldStarts: [StartedCall] = []
    private var finished = false
    private var queue: [Queued] = []
    private var state: JSONValue = .null
    private var round: Round?
    private var rounds = 0
    private var seen: [String: Int] = [:]
    private var file: AbilityStore.File
    var version: String { file.bodyDigest }
    private(set) var trialID: String?
    private let seed: AbilityStore.File
    private var failed: Set<String> = []
    private var helper: OwnedProgramRunner.Held?
    private var arrivals: [Happening] = []
    private var helperRetried: Set<String> = []

    init(dataRoot: URL, surface: String, stop: URL?, context: LazyContextBox, log: [JSONValue], turn: Turn, deadlines: OperationDeadlines) async throws {
        self.askID = turn.id
        self.deadlines = deadlines
        self.dataRoot = dataRoot; self.surface = surface; self.stop = stop; self.log = log
        self.context = context
        let store = AbilityStore(dataRoot: dataRoot)
        seed = try TurnWeigh.seed()
        let selection = try AbilityStore.withLock {
            try Self.read(store, .current).map { ($0, try Self.trial(store, $0)) }
        }
        if let selection {
            file = selection.0
            trialID = selection.1
        } else {
            let installed = try await Self.install(seed, store: store, turn: turn)
            file = installed.0
            trialID = installed.1
        }
    }

    private static func trial(_ store: AbilityStore, _ file: AbilityStore.File) throws -> String? {
        let trial = try store.runState(id: id)?["trial"]?.objectValue
        return trial?["version"] == .string(file.bodyDigest) ? trial?["trial_id"]?.stringValue : nil
    }

    private static func install(_ seed: AbilityStore.File,
                                store: AbilityStore, turn: Turn) async throws -> (AbilityStore.File, String?) {
        do {
            let prepared = await prepareSeed(seed, store: store)
            return try await asStem(turn: turn) { turn in
                try AbilityStore.withLock {
                    if let latest = try Self.read(store, .current) { return (latest, try Self.trial(store, latest)) }
                    let seed = try Self.sealedSeed(seed, candidate: prepared.get(), store: store)
                    try store.installSeed(seed, turn: turn) { _ in false }
                    guard let selected = try Self.read(store, .current) else {
                        throw store.repairFailure(source: store.root.appendingPathComponent("turn.js"),
                            detail: "A retained ability occupies the turn id; the shipped turn was not installed.")
                    }
                    return (selected, nil)
                }
            }
        } catch {
            let owner = store.root.appendingPathComponent("turn.js")
            throw store.repairFailure(source: owner,
                detail: "The turn part could not be installed at \(owner.path): \(error.localizedDescription). This turn ended incomplete.")
        }
    }

    private static func prepareSeed(_ seed: AbilityStore.File, store: AbilityStore) async -> Result<OwnedProgramStore.Candidate, Error> {
        do {
            let analysis = try await OwnedProgramRunner(dataRoot: store.dataRoot).analyze(seed.body)
            return .success(try OwnedProgramStore.turnCandidate(seed, analysis: analysis))
        } catch { return .failure(error) }
    }

    private static func sealedSeed(_ seed: AbilityStore.File, candidate: OwnedProgramStore.Candidate, store: AbilityStore) throws -> AbilityStore.File {
        guard case .int(let version)? = seed.metadata["version"] else { throw CocoaError(.fileReadCorruptFile) }
        return try OwnedProgramStore(root: store.root).bundledSeed(candidate, version: version,
            key: ManifestSigner(dataRoot: store.dataRoot).checkedSigningKey())
    }

    mutating func deliver(_ events: [JSONValue], met: MetAct? = nil, invocations: [String]? = nil,
                          expected: Set<String> = [], unconfirmed: Set<String> = [],
                          facts: [String: JSONValue] = [:], turn: Turn) async throws {
        try checkAsk(turn.id)
        let first = log.count
        let steering = PeerDataTaint.carried(turn: turn, surface: surface)
        let ask: JSONValue = .object([
            "id": .string(turn.id), "principal": .string(turn.originPrincipal),
            "steered_by": .array(steering.sources.map(JSONValue.string)),
            "elevated": .array(steering.elevated.map(JSONValue.string)),
            "file_access_ceiling": .array(turn.fileAccessCeiling.modes.map(JSONValue.string)),
        ])
        if let invocations, invocations.count != events.count {
            throw TurnEngineError.turnPartFailed("The dispatch results lost their invocation identities.")
        }
        log += events.enumerated().map { slot, event in
            var row: [String: JSONValue] = ["event": event, "ask": ask]
            row["met"] = met?.saved
            if let invocations {
                row["invocationID"] = .string(invocations[slot])
                row["transcript"] = .bool(expected.contains(invocations[slot]))
                if unconfirmed.contains(invocations[slot]) { row["unconfirmed"] = .bool(true) }
            }
            row.merge(facts) { original, _ in original }
            return .object(row)
        }
        do throws(TurnPartStepError) { for index in first..<log.count { try await step(index, turn: turn) } }
        catch {
            _ = try await heal(error, turn: turn)
        }
    }

    mutating func resume(turn: Turn) async throws -> Bool {
        try checkAsk(turn.id)
        if Task.isCancelled || ChatCancelFlag.isRaised(stop) { throw CancellationError() }
        try validateLog()
        return try await rebuild(turn: turn, startingHeld: true)
    }

    mutating func next(turn: Turn, current: TurnStem.Tally.Proposal?) async throws -> Effect? {
        try checkAsk(turn.id)
        while true {
            if Task.isCancelled || ChatCancelFlag.isRaised(stop) { throw CancellationError() }
            guard let item = queue.first else {
                if finished { return nil }
                _ = try await heal(.programFault(code: "stalled", why: "Its steps left the turn with nothing to do and no reply.end."), turn: turn)
                continue
            }
            try checkAsk(item.askID)
            if case .app(let app) = item.effect, !app.matches(current) {
                _ = try await heal(.programFault(code: "malformed", why: "Its app effect no longer names the current model call."), turn: turn)
                continue
            }
            queue.removeFirst()
            log.append(.object(["start": .object(item.start())]))
            if let event = log[item.step].objectValue?["event"]?.objectValue, event["type"] == .string("provider_failure") {
                let shim: String?
                switch item.effect {
                case .model: shim = "L22"
                case .stream(let text) where event["text"] == .string(text): shim = "L23"
                default: shim = nil
                }
                if let shim {
                    TurnTraceBus.fireFromContext(kind: "shim.fired", payload: .object(["id": .string(shim), "site": .string("TurnProgram.swift:next")]), turn: turn)
                }
            }
            if case .end = item.effect { endReply(step: item.step) }
            if case .after = item.effect { afterTurn = true }
            return item.effect
        }
    }

    private func checkAsk(_ id: String) throws {
        guard id == askID else { throw TurnEngineError.turnPartFailed("The turn part and its effects belong to a different ask.") }
    }

    mutating func batch(_ first: App, current: TurnStem.Tally.Proposal?, turn: Turn) throws -> [App] {
        try checkAsk(turn.id)
        var calls = [first]
        while let item = queue.first, case .app(let app) = item.effect,
              app.authored == first.authored, app.matches(current) {
            if Task.isCancelled || ChatCancelFlag.isRaised(stop) { throw CancellationError() }
            try checkAsk(item.askID)
            queue.removeFirst()
            log.append(.object(["start": .object(item.start())]))
            calls.append(app)
        }
        return calls
    }

    var replied: Bool {
        if case .after? = queue.first?.effect { return false }
        return finished
    }

    private mutating func endReply(step: Int?) {
        finished = true
        let reading = step.flatMap { log[$0].objectValue?["event"]?.objectValue?["reflect"]?.objectValue }
        quietReflection = reading?["quiet"] == .bool(true) ? reading?["class"]?.stringValue : nil
    }

    mutating func planReceipts(_ invocations: [String], expected: Set<String>) {
        var remaining = Set(invocations)
        for index in log.indices.reversed() {
            if remaining.isEmpty { break }
            guard var start = log[index].objectValue?["start"]?.objectValue,
                  let id = start["invocationID"]?.nonblankString, remaining.remove(id) != nil else { continue }
            start["transcript"] = .bool(expected.contains(id))
            log[index] = .object(["start": .object(start)])
        }
    }

    func closingRow() -> [String: JSONValue]? {
        guard let end = log.lastIndex(where: { $0.objectValue?["start"]?.objectValue?["id"]?.stringValue?.hasPrefix("reply.end:") == true }),
              let step = log[end].objectValue?["start"]?.objectValue?["step"]?.exactIntegerValue,
              step >= 0, step < end, let row = log[step].objectValue,
              row["ask"]?.objectValue?["id"] == .string(askID),
              let words = row["event"]?.objectValue?["say"]?.stringValue, words == answered,
              let stream = log[step..<end].lastIndex(where: { $0.objectValue?["streamed"] != nil }), stream > step,
              log[stream].objectValue?["streamed"] == .string(words),
              let start = log[stream - 1].objectValue?["start"]?.objectValue,
              start["step"]?.exactIntegerValue == step, start["id"]?.stringValue?.hasPrefix("reply.stream:") == true,
              !log[(step + 1)...].contains(where: { $0.objectValue?["arrival"] != nil || $0.objectValue?["event"] != nil }) else { return nil }
        return row
    }

    func answerEdge(in reply: String, from row: [String: JSONValue]) -> AnswerEdge.Saved? {
        guard let form = row["answerEdge"], let words = row["event"]?.objectValue?["say"]?.stringValue,
              let edge = try? form.decodedExactly(as: AnswerEdge.self), edge.words == words else { return nil }
        return AnswerEdge.Saved(edge: edge, in: reply)
    }

    mutating func kept(through end: Int) {
        log.append(.object(["keptEnd": .int(Int64(end))]))
    }

    mutating func sent(_ text: String) {
        answered += text
        log.append(.object(["streamed": .string(text)]))
    }

    mutating func show(_ memories: [RecalledMemory]) throws {
        guard !memories.isEmpty else { return }
        log.append(.object(["shown": try .fromEncodable(ShownRecall(at: Date(), memories: memories))]))
    }

    mutating func readArrival(_ offer: ChatTurnSteering.Offer) throws {
        guard case .object(var fields) = try JSONValue.fromEncodable(offer.reading) else {
            throw TurnEngineError.turnPartFailed("The arrival could not be saved as a reading.")
        }
        fields["run"] = .string(offer.turn.run)
        fields["turn"] = .string(offer.turn.id)
        fields["words"] = .string(offer.arrival.words)
        fields["hidden"] = .bool(offer.arrival.row == .hidden)
        fields["messageID"] = offer.turn.rows.pinnedUserMessageID.map(JSONValue.string)
        fields["attentionBatch"] = offer.batchID.map(JSONValue.string)
        fields["workReturn"] = .bool(offer.work != nil)
        log.append(.object(["arrival": .object(fields)]))
    }

    func arrivalIDs() throws -> [String: String] {
        var ids: [String: String] = [:]
        for row in log {
            guard let saved = row.objectValue?["arrival"] else { continue }
            guard case .object(let fields) = saved, case .string(let run)? = fields["run"], case .string(let turn)? = fields["turn"] else {
                throw TurnEngineError.turnPartFailed("The saved arrival identity is incomplete; repair its turn checkpoint.")
            }
            ids[run] = turn
        }
        return ids
    }

    private mutating func heldHelper() throws -> OwnedProgramRunner.Held {
        if let helper { return helper }
        let held = try OwnedProgramRunner(dataRoot: dataRoot).holdTurn(file)
        helper = held
        return held
    }

    mutating func hear(_ offer: ChatTurnSteering.Offer, turn: Turn) async throws -> Bool {
        try checkAsk(turn.id)
        var trace: [String: JSONValue] = ["arrival": .string(offer.turn.run), "sourceDigest": .string(file.bodyDigest)]
        var ranHelper = false
        do {
            let happening: JSONValue = .object([
                "kind": .string("arrival"), "who": .string(offer.turn.originPrincipal),
                "door": .string(offer.turn.arrivalSurface(authorizing: offer.arrival.surface)),
                "words": .string(offer.arrival.words),
                "trust": .string(offer.turn.untrustedSteering ? "untrusted" : "trusted"),
                "steered_by": .array((offer.turn.peerSteering?.checkpointSources ?? []).map(JSONValue.string)),
            ])
            let felt: JSONValue = .object(["runtime": context.opened?.context.turnReach.runtime ?? .null,
                "notebook": .object(try AttentionNotebook.read(dataRoot: dataRoot))])
            let input: JSONValue = .object(["hear": .object(["happening": happening, "felt": felt])])
            let held = try heldHelper()
            ranHelper = true
            let receipt = await held.step(input: input, host: TurnWeigh.Host(),
                execution: .init(turn: turn, surface: surface, deadlines: deadlines))
            if Task.isCancelled || ChatCancelFlag.isRaised(stop) {
                helper = nil
                throw CancellationError()
            }
            guard case .object(let out) = receipt, out["status"] == .string("ok"),
                  case .object(let returned)? = out["returned"] else {
                helper = nil
                throw TurnEngineError.turnPartFailed("hear did not complete: " + (try receipt.serialize(pretty: false)))
            }
            let cut: Bool
            if returned["grown"] == .bool(false) {
                trace["status"] = .string("ungrown"); cut = false
            } else if returned["heard"] == nil || returned["heard"] == .null {
                trace["status"] = .string("heard"); cut = false
            } else if case .object(let said)? = returned["heard"],
                      said["cut"] == nil || said["cut"] == .bool(false) || said["cut"] == .bool(true) {
                trace["status"] = .string("heard"); cut = said["cut"] == .bool(true)
            } else {
                helper = nil
                throw TurnEngineError.turnPartFailed("hear must return {cut: true}, {cut: false}, or nothing.")
            }
            trace["cut"] = .bool(cut)
            TurnTraceBus.fireFromContext(kind: "attention.hear", surface: surface, payload: .object(trace), turn: turn)
            return cut
        } catch {
            if ranHelper { helper = nil }
            if Task.isCancelled || ChatCancelFlag.isRaised(stop) || error is CancellationError { throw CancellationError() }
            let why = TurnTraceRedactor.redactText(error.localizedDescription)
            trace["status"] = .string("failed"); trace["cut"] = .bool(false); trace["cause"] = .string(why)
            TurnTraceBus.fireFromContext(kind: "attention.hear", surface: surface, payload: .object(trace), turn: turn)
            arrivals.append(Happening(.body, subject: "turn", door: "stem", who: "self",
                words: "Your hear could not judge an arrival, so the turn went on and reads it at the next boundary. ability.read turn shows its code. The cause: " + why,
                once: "turn-hear:" + file.bodyDigest))
            return false
        }
    }

    mutating func tellAgent() {
        for happening in arrivals { Attention.post(happening, dataRoot: dataRoot) }
        arrivals = []
    }

    enum TurnPartStepError: Error {
        case programFault(code: String, why: String)
        case helperFailure(code: String, why: String)
        case stopped
        case storageUnavailable(any Error)
    }

    private static func read(_ store: AbilityStore, _ slot: AbilityStore.Slot) throws -> AbilityStore.File? {
        let found = try store.read(id: id, slot: slot)
        if let found, found.kind != .turn {
            throw store.repairFailure(source: try store.path(id: id, slot: slot, pathExtension: found.pathExtension),
                                      detail: "The turn slot does not hold a turn part.")
        }
        return found
    }

    private mutating func reconstruct(turn: Turn, startingHeld: Bool) async throws(TurnPartStepError) -> Bool {
        state = .null; queue = []; round = nil; rounds = 0; seen = [:]
        opening = nil; finished = false; afterTurn = false; quietReflection = nil; answered = ""
        var recovery = Recovery()
        let pendingFrom = Recovery.pendingFrom(log)
        for index in log.indices {
            guard case .object(let entry) = log[index] else { continue }
            if case .object(let start)? = entry["start"], case .string(let identity)? = start["id"] {
                let item = Recovery.consume(identity, start: start, queue: &queue)
                if identity.hasPrefix("reply.end:") {
                    let source = start["step"]?.exactIntegerValue.flatMap { (0..<index).contains($0) ? $0 : nil }
                    endReply(step: source ?? item?.step)
                }
                if identity.hasPrefix("after:") { afterTurn = true }
                var call: JSONValue?
                if let step = start["round"]?.exactIntegerValue, step >= 0, step < index,
                   let at = start["index"]?.exactIntegerValue,
                   let calls = log[step].objectValue?["event"]?.objectValue?["calls"]?.arrayValue, calls.indices.contains(at) {
                    call = calls[at]
                } else if case .app(let app)? = item?.effect, let input = app.input {
                    call = .object(["id": .string(app.id), "tool": .string("app"), "input": .object(input)])
                }
                recovery.started(identity, start: start, at: index, authored: call)
            } else if case .string(let text)? = entry["streamed"] {
                answered += text
            } else if case .object(let event)? = entry["event"] {
                recovery.receive(event, row: entry, round: round, queue: &queue)
                try await step(index, turn: turn, replaying: true)
                if index < pendingFrom, let issued = entry["issued"]?.arrayValue {
                    let identities = Set(issued.compactMap(\.stringValue))
                    queue.removeAll { item in
                        guard item.step == index else { return false }
                        if case .model = item.effect { return false }
                        return !identities.contains(item.identity)
                    }
                }
                if let round, case .array(let calls)? = event["calls"] {
                    recovery.remember(calls, round: round)
                }
            }
        }
        if startingHeld {
            for item in queue {
                guard case .app(let app) = item.effect, app.held != nil else { continue }
                let start = item.start()
                log.append(.object(["start": .object(start)]))
                recovery.started(item.identity, start: start, at: log.count - 1, authored: nil)
            }
        }
        uncertain = recovery.uncertain
        heldStarts = recovery.heldStarts
        return startingHeld && recovery.resume(&queue)
    }

    private mutating func rebuild(turn: Turn, startingHeld: Bool = false) async throws -> Bool {
        do throws(TurnPartStepError) { return try await reconstruct(turn: turn, startingHeld: startingHeld) }
        catch {
            return try await heal(error, turn: turn, startingHeld: startingHeld)
        }
    }

    private mutating func step(_ index: Int, turn: Turn, replaying: Bool = false) async throws(TurnPartStepError) {
        guard case .object(var entry) = log[index], case .object(let event)? = entry["event"] else { return }
        var logged: [String: JSONValue] = [:]
        if case .object(let answers)? = entry["reach"] { logged = answers }
        let host = Reach(context: context, dataRoot: dataRoot, answers: logged)
        defer { entry["reach"] = .object(host.answers); log[index] = .object(entry) }
        var input = event
        DoorOperations.presentRound(in: &input, log: log[index...])
        input["ask"] = entry["ask"]
        let savedHold = entry["held"]?.nonblankString
            ?? entry["held"]?.objectValue?.values.compactMap(\.nonblankString).first
        var request: [String: JSONValue] = ["state": state, "event": .object(input)]
        if replaying { request["roundHold"] = savedHold.map(JSONValue.string) ?? .null }
        let answer = try await run(.object(request), host: host, turn: turn)
        guard let next = answer["state"], case .array(let list)? = answer["do"] else {
            throw .programFault(code: "malformed", why: "Its step returned no {state, do: [effects]}.")
        }
        var calls: [JSONValue] = []
        if case .array(let given)? = event["calls"] { calls = given }
        let roundHold = (savedHold ?? answer["roundHold"]?.nonblankString).map(JSONValue.string)
        if event["type"] == .string("model") || event["type"] == .string("provider_failure") {
            if let roundHold { entry["held"] = roundHold }
            rounds += 1
            round = (rounds, index, calls.map { if case .object(let call) = $0, case .string(let id)? = call["id"] { id } else { "" } }, [],
                     calls.indices.map { at in
                let met = entry["met"].flatMap { MetAct.holds($0, call: at) ? $0.objectValue?["words"] : nil }
                let words = [roundHold, met].compactMap { $0?.nonblankString }
                return words.isEmpty ? nil : .string(words.joined(separator: "\n\n"))
            })
        } else if event["type"] != .string("result") { round = nil }
        var effects: [Queued] = []
        var ended = false
        var modelPending = queue.contains { if case .model = $0.effect { true } else { false } }
        for (place, item) in list.enumerated() {
            let decoded = try Effect(item, step: index, place: place, round: &round, opening: &opening, answers: host.answers)
            if ended, decoded.name != "after" {
                throw .programFault(code: "malformed", why: "Its step returned \(decoded.name) after reply.end; only the after line follows.")
            }
            switch decoded {
            case .model:
                modelPending = true
            case .app(let call) where !call.authored && modelPending:
                throw .programFault(code: "malformed", why: "Its app effect selects a proposal after asking for another model round.")
            case .end: ended = true
            default: break
            }
            var identity: String
            if case .app(let app) = decoded { identity = app.identity }
            else if let own = item.objectValue?["id"]?.stringValue, !own.isEmpty { identity = decoded.name + ":" + own }
            else {
                identity = decoded.name + ":" + (try Self.digest(item))
                seen[identity, default: 0] += 1
                identity += "#\(seen[identity] ?? 1)"
            }
            effects.append(Queued(effect: decoded, identity: identity, step: index, askID: turn.id))
        }
        if !replaying {
            entry["issued"] = .array(effects.map { .string($0.identity) })
        }
        state = next
        queue += effects
        if event["type"] == .string("model"), calls.isEmpty, case .string(let text)? = event["text"] { answered += text }
    }

    private mutating func run(_ input: JSONValue, host: Reach, turn: Turn) async throws(TurnPartStepError) -> [String: JSONValue] {
        let opening = helper == nil
        if Task.isCancelled || ChatCancelFlag.isRaised(stop) { throw .stopped }
        let held: OwnedProgramRunner.Held
        do { held = try heldHelper() }
        catch is CancellationError { throw .stopped }
        catch {
            let code = (error as? SenseFailure)?.code ?? "helper_start_failed"
            TurnTraceBus.fireFromContext(kind: "turn.part.unavailable", surface: surface,
                payload: .object(["phase": .string("admission"), "reason": .string(code),
                                  "detail": .string(error.localizedDescription)]), turn: turn)
            throw .helperFailure(code: code, why: "\(error.localizedDescription) Helper: \(SenseHostLocator.helperURL.path).")
        }
        let started = DispatchTime.now().uptimeNanoseconds
        let receipt = await held.step(input: input, host: host,
            execution: .init(turn: turn, surface: surface, deadlines: deadlines))
        if case .failure(let error)? = context.reading { throw .storageUnavailable(error) }
        if opening, case .object(let out) = receipt {
            var payload: [String: JSONValue] = ["reused": .bool(held.reused),
                "sourceDigest": .string(file.bodyDigest), "version": .string(file.bodyDigest),
                "elapsedMs": .int(Int64((DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000))]
            payload["status"] = out["status"]
            if case .bool(let reused)? = out["programReused"] {
                payload["programReused"] = .bool(reused)
                payload["freshContext"] = .bool(true)
            }
            TurnTraceBus.fireFromContext(kind: "turn.part.helper", surface: surface, payload: .object(payload), turn: turn)
        }
        if Task.isCancelled || ChatCancelFlag.isRaised(stop) { throw .stopped }
        guard case .object(let out) = receipt, out["status"] == .string("ok") else {
            helper = nil
            var why = "The helper returned no terminal receipt.", code = "helper_receipt_invalid"
            var remedy: JSONValue?
            var helperFailure = true
            if case .object(let fields) = receipt {
                if case .string(let status)? = fields["status"] {
                    code = status; why = "The helper returned \(status) without failure detail."
                }
                if case .string(let reason)? = fields["reason"] { code = reason }
                if case .string(let detail)? = fields["detail"] { why = detail }
                if case .object(let stopped)? = fields["stopped"] {
                    if stopped["reason"] == .string("cancelled") { throw .stopped }
                    if case .string(let reason)? = stopped["reason"] { code = reason }
                    if case .string(let detail)? = stopped["detail"] { why = detail }
                }
                if case .object(let error)? = fields["error"] {
                    if case .string(let message)? = error["message"] { why = message }
                    if case .string(let reason)? = error["reason"] { code = reason }
                    remedy = error["remedy"]
                    helperFailure = error["origin"] != .string("javascript")
                }
            }
            TurnTraceBus.fireFromContext(kind: "turn.part.unavailable", surface: surface,
                payload: .object(["phase": .string("execution"), "reason": .string(code), "detail": .string(why),
                                  "remedy": remedy ?? .null]), turn: turn)
            throw helperFailure ? TurnPartStepError.helperFailure(code: code, why: why) : .programFault(code: code, why: why)
        }
        guard case .object(let answer)? = out["returned"] else {
            throw .programFault(code: "malformed", why: "Its step returned no {state, do: [effects]}.")
        }
        return answer
    }

    private mutating func heal(_ failure: TurnPartStepError, turn: Turn, startingHeld: Bool = false) async throws -> Bool {
        let code: String, why: String, helperFailure: Bool
        switch failure {
        case .programFault(let reason, let detail): (code, why, helperFailure) = (reason, detail, false)
        case .helperFailure(let reason, let detail): (code, why, helperFailure) = (reason, detail, true)
        case .stopped: throw CancellationError()
        case .storageUnavailable(let cause): throw cause
        }
        let broken = file
        let retryHelper = helperFailure && !helperRetried.contains(broken.bodyDigest)
        if !retryHelper { failed.insert(broken.bodyDigest) }
        helper = nil
        let store = AbilityStore(dataRoot: dataRoot), seed = seed, failed = failed
        let prepared = await Self.prepareSeed(seed, store: store)
        let outcome = try await Self.asStem(turn: turn) { (turn: Turn) throws -> (file: AbilityStore.File, swapped: Bool, kept: String, freshHelper: Bool, trial: String?) in
            try AbilityStore.withLock {
                guard let current = try Self.read(store, .current) else {
                    throw store.repairFailure(source: store.root.appendingPathComponent("turn.js"),
                                              detail: "The failing turn's current slot disappeared before recovery.")
                }
                guard current.bodyDigest == broken.bodyDigest else {
                    guard !failed.contains(current.bodyDigest) else {
                        throw store.repairFailure(source: store.root.appendingPathComponent("turn.js"),
                                                  detail: "A concurrently selected turn version already failed this turn.")
                    }
                    return (current, false, "", false, try Self.trial(store, current))
                }
                if retryHelper { return (current, false, "", true, nil) }
                let previous = try Self.read(store, .previous)
                let chosen: AbilityStore.File
                let kept: String
                do {
                    if let back = previous, !failed.contains(back.bodyDigest) {
                        chosen = back
                        kept = "\(Self.name(broken, seed: seed)) is kept as abilities/turn.prev.js."
                        try store.swap(id: Self.id, turn: turn)
                    } else if failed.contains(seed.bodyDigest) {
                        throw TurnEngineError.turnPartFailed("No unfailed turn program remains after \(code): \(why)")
                    } else {
                        chosen = try Self.sealedSeed(seed, candidate: prepared.get(), store: store)
                        if let previous {
                            kept = "abilities/turn.prev.js still holds \(Self.name(previous, seed: seed))."
                            try store.write(chosen, turn: turn)
                        } else {
                            kept = "\(Self.name(broken, seed: seed)) is kept as abilities/turn.prev.js."
                            try store.write(chosen, slot: .previous, turn: turn)
                            try store.swap(id: Self.id, turn: turn)
                        }
                    }
                    return (chosen, true, kept, false, nil)
                } catch {
                    throw store.repairFailure(source: store.root.appendingPathComponent("turn.js"),
                                              detail: "Authored turn recovery could not be committed: \(error.localizedDescription)")
                }
            }
        }
        file = outcome.file
        if !outcome.freshHelper { trialID = outcome.trial }
        if outcome.freshHelper { helperRetried.insert(broken.bodyDigest) }
        var trial: (closed: JSONValue?, failure: String?) = (nil, nil)
        if outcome.swapped {
            let cause = helperFailure ? "The turn helper failed" : "The turn program threw"
            trial = await Self.setTrialAside(store, version: broken.bodyDigest, why: """
                \(cause) (\(code)) and the stem swapped back to \(Self.name(file, seed: seed)) (\(file.bodyDigest.prefix(12))).
                """, turn: turn)
        }
        var recovered: [String: JSONValue] = [
            "reason": .string(code), "detail": .string(why),
            "fromDigest": .string(broken.bodyDigest), "sourceDigest": .string(file.bodyDigest),
            "program": .string(file.bodyDigest == seed.bodyDigest ? "seed" : outcome.swapped ? "previous" : "current"),
            "swapped": .bool(outcome.swapped),
            "freshHelper": .bool(outcome.freshHelper), "helperFailure": .bool(helperFailure),
        ]
        if let closed = trial.closed { recovered["trial"] = closed }
        if let failure = trial.failure { recovered["trial_error"] = .string(failure) }
        TurnTraceBus.fireFromContext(kind: "turn.part.recovered", surface: surface, payload: .object(recovered), turn: turn)
        if outcome.freshHelper {
            arrivals.append(Happening(.body, subject: "turn", door: "stem", who: "self",
                words: "Your turn helper failed (\(code)); the stem replayed \(Self.name(file, seed: seed)) with a fresh helper lease. "
                    + "The helper cause still needs repair.",
                once: "turn-heal:helper:" + broken.bodyDigest, shows: why))
        }
        if outcome.swapped {
            let from = Self.name(broken, seed: seed), to = Self.name(file, seed: seed)
            TurnObservation.record(.healed(from: from, to: to, why: why), surface: surface, turn: turn)
            var line = "Your turn part \(from) failed (\(code)), so I swapped in \(to) and replayed the same turn through it. " + outcome.kept
            if trial.closed != nil { line += " Its trial is set aside." }
            let steering = (turn.peerSteering?.checkpointSources ?? []).filter { !PeerDataTaint.ownerTrusts(turn.dataRoot, $0) }
            if !steering.isEmpty { line += " The turn was steered by \(steering.joined(separator: ", "))." }
            arrivals.append(Happening(.body, subject: "turn", door: "stem", who: "self", words: line,
                once: "turn-heal:" + broken.bodyDigest, shows: why))
        }
        return try await rebuild(turn: turn, startingHeld: startingHeld)
    }

    private static func setTrialAside(_ store: AbilityStore, version: String, why: String, turn: Turn) async -> (closed: JSONValue?,
        failure: String?) {
        await Task.detached { () -> (closed: JSONValue?, failure: String?) in
            do {
                let closed = try AbilityStore.withLock { () throws -> JSONValue? in
                    guard try store.states()[Self.id]?.objectValue?["trial"]?.objectValue?["version"]?.stringValue == version else { return nil }
                    return try store.changeTrial(id: Self.id, .judged(verdict: "set_aside", why: why), turn: turn)
                }
                return (closed, nil)
            } catch {
                return (nil, error.localizedDescription)
            }
        }.value
    }

    private static func name(_ file: AbilityStore.File, seed: AbilityStore.File) -> String {
        if file.bodyDigest == seed.bodyDigest { return "the seed" }
        if case .int(let version)? = file.metadata["version"] { return "v\(version)" }
        return "version " + file.bodyDigest.prefix(8)
    }

    private static func asStem<T: Sendable>(turn: Turn, _ write: @escaping @Sendable (Turn) throws -> T) async throws -> T {
        let stem = turn.with(\.peerSteering, nil).with(\.origin, nil).with(\.envelope, .native("turn-stem"))
        return try await Task.detached { try write(stem) }.value
    }

    private final class Reach: NoEffectsTurnHost {
        let context: LazyContextBox
        let dataRoot: URL
        private let logged: Mutex<[String: JSONValue]>
        var answers: [String: JSONValue] { logged.withLock { $0 } }

        init(context: LazyContextBox, dataRoot: URL, answers: [String: JSONValue]) {
            self.context = context; self.dataRoot = dataRoot; logged = Mutex(answers)
        }

        func reach(_ name: String, execution: OwnedProgramExecution) async throws -> JSONValue {
            if let known = logged.withLock({ $0[name] }) { return known }
            let value: JSONValue
            switch name {
            case "persona":
                let gathered = try await context.ensurePrepared().turnReach
                value = .object(["prompt": .string(gathered.persona), "guidance": .string(gathered.guidance),
                                 "expression": gathered.expression])
            case "pins": value = .array(try await context.ensurePrepared().turnReach.pins.map(JSONValue.string))
            case "recall": value = .string(try await context.ensurePrepared().turnReach.recall)
            case "body": value = try await context.ensurePrepared().turnReach.body
            case "notebook": value = .object(try AttentionNotebook.read(dataRoot: dataRoot))
            case "context":
                let prepared = try await context.ensurePrepared()
                let gathered = prepared.turnReach
                value = .object(["packet": .string(gathered.packet),
                                 "history": .string(gathered.history), "facts": .array(gathered.facts.map(JSONValue.string)),
                                 "tools": .array(prepared.toolSchemas.map { .string($0.name) }), "runtime": gathered.runtime])
                let recalled = try JSONValue.fromEncodable(gathered.recalled)
                logged.withLock { $0[TurnProgram.recalledReach] = recalled }
            default: throw SenseFailure(code: "unknown_reach", message:
                "turn.\(name)() is not in the turn part's reach; it has persona, pins, recall, context, body and notebook.")
            }
            logged.withLock { $0[name] = value }
            return value
        }

        func doorInput(id: String, given: [JSONValue]) -> Result<[String: JSONValue], OwnedProgramRunner.ScriptError> {
            .failure(.init(reason: "effects_only", detail: """
                The agent's turn acts by returning {effect: "app", call: {tool: "app", input: {action: "\(id)", args: {…}}}}; the stem runs it once through \
                the door and steps the result. A call inside the step would run again whenever the step replays.
                """))
        }
    }
}
