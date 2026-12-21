import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Until.swift` | A pane's `until`, checked once at admission: closed, turn or a deadline for this showing alone (duration or ISO time, settled through the same HUD hold check, cancelled on replacement or retirement), else the pane's closed or turn on a re-show, else the user's standing choice (`hud.set {pane_until}`, closed by default); turn settles the pane when the newest turn that showed it ends: its `turn.record` reads read once more and drawn, its interval reads stop, its signal-driven reads stay heard, and that presentation is published as leaving (not when the turn had already ended at the show), which the HUD lets go unless the user has hold of it; every `turn.record` read of a pane, resolved as the door resolves it, is bound to the showing turn (a re-show in a later turn rebinds it) and hears its record's moves, and a read naming another turn is refused |

extension ConversationPanes {
    enum Until: Sendable, Equatable {
        case closed, turn, at(Date)
    }

    static let untilKey = "nativeagent.paneUntil"

    static var standingUntil: String {
        UserDefaults.standard.string(forKey: untilKey) == "turn" ? "turn" : "closed"
    }

    static let untilTeaching = "Use until:\"closed\" for a pane the user asked to see, until:\"turn\" for work in progress, "
        + "or a future time like until:\"in 15 minutes\" or until:\"at <ISO time with offset>\" for this showing only. "
        + "At turn end or the given time the HUD lets go unless the user holds the pane. In Work it stays."

    static func admitUntil(verb: String, input: [String: JSONValue]) throws(PartCallError) -> Until? {
        guard let until = input["until"], until != .null else { return nil }
        let result: Until
        switch until {
        case .string("closed"): result = .closed
        case .string("turn"): result = .turn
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
        let named = input["face"] != nil || input["code"] != nil || !JSONValue.trimmedStringOrEmpty(input["id"]).isEmpty
        guard verb == "show_pane", JSONValue.trimmedStringOrEmpty(input["value"]) == "face", input["close"]?.boolValue != true, named else {
            throw PartCallError(code: "until_without_face", message: "until goes with pane.show view:\"face\" and the pane it shows, "
                + "by its face or code or its id. " + untilTeaching + " Nothing was shown.")
        }
        return result
    }

    static func inherited(_ pane: Pane?) -> Until {
        switch pane?.until {
        case .closed?: .closed
        case .turn?: .turn
        case .at?, nil: standingUntil == "turn" ? .turn : .closed
        }
    }

    func hold(_ pane: Pane) {
        held[pane.key]?.expiry?.cancel()
        var pane = pane
        pane.expiry = nil
        held[pane.key] = pane
        remember(pane)
        listenForEnds()
    }

    func startExpiry(session: String, id: String, shown: String) {
        let key = PageFaceKey.pane(session, id)
        guard let pane = held[key], pane.shown == shown, case let .at(end) = pane.until, pane.expiry == nil else { return }
        held[key]?.expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
            catch { return }
            await self?.finish(key, shown: shown, leaves: true)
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
            let heard = read.on + [TurnRecord.stepSignal, TurnRecord.planSignal].filter { !read.on.contains($0) }
            bound[name] = LiveFaces.Read(action: TurnRecord.action, args: args, on: heard, every: read.every)
        }
        return bound
    }

    static func quieted(_ reads: [String: LiveFaces.Read]) -> [String: LiveFaces.Read] {
        reads.compactMapValues { read in
            guard read.every != nil else { return read }
            return read.on.isEmpty ? nil : LiveFaces.Read(action: read.action, args: read.args, on: read.on, every: nil)
        }
    }

    static func untilWords(_ pane: Pane) -> String {
        let when: String
        switch pane.until {
        case .closed: return "\nIt stays until it is closed."
        case .turn: when = "when this turn ends"
        case .at(let end): when = "at " + LiveFaces.stamp(end)
        }
        return "\nIn the HUD it leaves " + when + ", unless the user has hold of it (in the Work pane it settles and stays). "
            + "Use until:\"closed\" to keep it open."
    }

    func listenForEnds() {
        let wanted = held.values.contains { $0.settlesWith != nil && !$0.quiet }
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

    func quietIfSettled(_ pane: Pane) async {
        guard let turn = pane.settlesWith else { return }
        let lane = TurnTracePersistLane(dataRootOverride: dataRoot)
        guard (try? await lane.terminalEvidence(forTurn: turn, acceptedAt: nil))?.hasTerminal == true else { return }
        await Self.settleRecord(turn, root: dataRoot)
        await turnEnded(turn, leaves: false)
    }

    @MainActor private static func settleRecord(_ turn: String, root: URL) async {
        await NativeAgentEngine.forRoot(root).turns.turnFaceProjection?.settleTurn(turn, at: Date())
    }

    func turnEnded(_ turn: String, leaves: Bool = true) async {
        let ending = held.values.filter { $0.settlesWith == turn && !$0.quiet }.map { ($0.key, $0.instanceID) }
        for (key, instance) in ending {
            guard let pane = held[key], Self.ending(pane, instance: instance, turn: turn) else { continue }
            var finals: [String: LiveFaces.Outcome] = [:]
            for (name, read) in pane.reads where TurnRecord.names(read.action) {
                finals[name] = await LiveFaces.Outcome.reading(read) { [tools] call in
                    try await tools.pageReply(call, envelope: .native("background:page-read"))
                }
            }
            guard var current = held[key], Self.ending(current, instance: instance, turn: turn) else { continue }
            for (name, outcome) in finals where current.reads[name] == pane.reads[name] {
                current.results[name] = outcome.after(current.results[name])
                current.drawnFrom = nil
            }
            held[key] = current
            await finish(key, shown: current.shown, leaves: leaves)
        }
        listenForEnds()
    }

    private func finish(_ key: String, shown: String, leaves: Bool) async {
        guard var current = held[key], current.shown == shown, !current.quiet else { return }
        current.quiet = true
        current.leaving = leaves
        held[key] = current
        await serve(current)
        guard held[key]?.shown == shown else { return }
        await recompute(key, moved: true)
    }

    static func ending(_ pane: Pane, instance: UUID, turn: String) -> Bool {
        pane.instanceID == instance && pane.settlesWith == turn && !pane.quiet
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
