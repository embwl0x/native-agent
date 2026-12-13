import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Until.swift` | A pane's `until`, checked once at admission: closed or turn, given on the call, else the pane's own on a re-show, else the user's standing choice (`hud.set {pane_until}`, closed by default); turn settles the pane when the newest turn that showed it ends: its `turn.record` reads read once more and drawn, its interval reads stop, its signal-driven reads stay heard, and that presentation is published as leaving (not when the turn had already ended at the show), which the HUD lets go unless the user has hold of it; every `turn.record` read of a pane, resolved as the door resolves it, is bound to the showing turn (a re-show in a later turn rebinds it) and hears its record's moves, and a read naming another turn is refused |

extension ConversationPanes {
    static let untilValues = ["closed", "turn"]
    static let untilKey = "nativeagent.paneUntil"

    static var standingUntil: String {
        UserDefaults.standard.string(forKey: untilKey) == "turn" ? "turn" : "closed"
    }

    static let untilTeaching = "until takes closed (the pane stays until it is closed) or turn (it settles to its final state when "
        + "this turn ends, then in the HUD it leaves unless the user has hold of it; in the Work pane it stays). A pane the user "
        + "asked to see stays: pass closed. A pane you make to show your work as you go passes turn. With no until, a re-show "
        + "keeps the pane's own (a turn pane then leaves with the newest turn that showed it) and a new pane takes the user's "
        + "standing choice, closed unless they chose otherwise; when the user says they want panes gone once the work is done, or "
        + "kept, set it with hud.set {pane_until}."

    static func untilRefusal(verb: String, view: String, input: [String: JSONValue]) -> PartCallError? {
        guard let until = input["until"], until != .null else { return nil }
        guard let word = until.stringValue, untilValues.contains(word) else {
            return PartCallError(code: "bad_until", message: untilTeaching + " Nothing was shown.")
        }
        let named = input["face"] != nil || input["code"] != nil || !JSONValue.trimmedStringOrEmpty(input["id"]).isEmpty
        guard verb == "show_pane", view == "face", input["close"]?.boolValue != true, named else {
            return PartCallError(code: "until_without_face", message: "until goes with pane.show view:\"face\" and the pane it shows, "
                + "by its face or code or its id; " + untilTeaching + " Nothing was shown.")
        }
        return nil
    }

    static func settling(_ until: JSONValue?, held: Pane?, turn: Turn) -> String? {
        let word = until?.stringValue ?? held.map { $0.settlesWith == nil ? "closed" : "turn" } ?? standingUntil
        return word == "turn" ? turn.id : nil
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
        pane.settlesWith == nil ? "\nIt stays until it is closed."
            : "\nIn the HUD it leaves when this turn ends, unless the user has hold of it (in the Work pane it settles and stays); "
                + "until:\"closed\" keeps it open."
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
            current.quiet = true
            current.leaving = leaves
            held[key] = current
            await serve(current)
            guard held[key]?.instanceID == instance, held[key]?.settlesWith == turn, held[key]?.quiet == true else { continue }
            await recompute(key, moved: true)
        }
        listenForEnds()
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
