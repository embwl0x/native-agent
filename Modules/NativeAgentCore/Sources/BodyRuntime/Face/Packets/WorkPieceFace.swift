import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `WorkPieceFace.swift` | A piece of work as one row (`desk/work:<handle>`): its name, what it is doing now, what the user asked that keeps it going, the version it chose, which its own row opens, or the newest thing, and since when, opening its own conversation, with the user's Stop, which ends the running round, its commands and its jobs, leaves the piece at rest and tells what ended, what is still ending and what had already left |

extension NativeAgentEngine {
    static let workItem = "work:"
    static let stopWork = "work.stop"

    @concurrent func workPieceFace(_ named: String) async throws -> PartFace {
        let handle = String(named.dropFirst(Self.workItem.count)), now = Date()
        let state = try await DeskStore(dataRoot: dataRoot).liveState()
        guard let item = state.items.first(where: { $0.handle == handle }) else {
            throw PartCallError(code: "item_unavailable", message: "That piece of work is no longer on the Desk.")
        }
        let plan = WorkInHand.isRoundCandidate(item, at: now) ? DeskSequencing.compute(state, now: now) : nil
        let going = if let plan {
            await WorkInHand.isGoing(item, in: state, plan: plan, live: Set(ChatTurnSteering.liveSessions(dataRoot: dataRoot)), dataRoot: dataRoot, at: now)
        } else { false }
        let (doing, tone) = await workStanding(item, in: state, plan: plan, going: going, at: now)
        let stands = !item.status.isTerminal && tone != .attention && item.round?.outcome != .stopped
        let stop = PartFace.Action(id: "stop", label: "Stop", doors: ["mac"], call: .init(Self.stopWork, ["handle": .string(handle)]))
        let version = Self.chosenRow(item, dataRoot: dataRoot)
        let newest = version == nil ? Self.newestWords(item).map { "Newest: " + $0 } : nil
        let details = [stands ? await askedWords(item) : nil, newest].compactMap { $0 }
            + (item.isStopped && !item.status.isTerminal ? await WorkRound.whatStopped(item, dataRoot: dataRoot) : [])
        let row = PartFace.Row(id: handle, title: doing, detail: details.isEmpty ? nil : details.joined(separator: "\n"),
            at: item.step?.filedAt, tone: tone, open: WorkConversation.isOpen(handle, dataRoot: dataRoot) ? "chat:" + item.workSession : nil,
            actions: stands ? [stop] : nil)
        let section = PartFace.Section(id: "work", style: .list,
            footer: going && BodyAwake.onBattery ? "On battery. It goes on while the lid is open." : nil, rows: [row] + [version].compactMap { $0 })
        return PartFace(title: item.plainTitle, line: doing, tone: tone, sections: [section])
    }

    private func workStanding(_ item: DeskItem, in state: DeskState, plan: DeskSequencing.Plan?, going: Bool, at now: Date) async -> (words: String, tone: PartFace.Tone) {
        if item.status.isTerminal { return (item.status == .done ? "Done" : "Let go", .done) }
        if item.isStopped { return ("Stopped by you", .quiet) }
        if let turn = ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).first(where: { $0.sessionId == item.workSession }) {
            if item.opensLook, (try? TurnCheckpoint.read(dataRoot: dataRoot, sessionId: turn.sessionId, turnId: turn.turnId))?.hiddenInput?.fresh == true {
                return ("Looking at it", .live)
            }
            let doing = await turns.turnFaceProjection?.record(turn: turn.turnId)?.doing
            return (doing.trimmedNonEmpty ?? "Working on it", .live)
        }
        if item.requiresOwnerInput { return (item.blockedReason.trimmedNonEmpty ?? "Waiting on you", .attention) }
        let live = Set(ChatTurnSteering.liveSessions(dataRoot: dataRoot))
        let standing = WorkInHand.standing(item, in: state, plan: plan ?? DeskSequencing.compute(state, now: now), live: live, dataRoot: dataRoot, at: now)
        return switch standing {
        case .going?: (item.opensLook ? "A fresh look is opening" : "The next round is opening", .live)
        case .resting(let words)?: (words, .quiet)
        case .waiting(let words)?: (words, going ? .live : .quiet)
        case nil: ("Not going", .quiet)
        }
    }

    @concurrent private func askedWords(_ item: DeskItem) async -> String? {
        guard let step = item.step, step.owedToPerson else { return nil }
        let known = "Going on because you asked."
        switch step.asFirstAsked {
        case nil: return known
        case false?: return known + " What it is for has changed since."
        case true?: break
        }
        guard let session = step.session, let run = step.run, NativeAgentChatSessionID.normalizedPathComponent(session) == session,
              let rows = try? await StandingTranscripts.saved(at: DataRootPaths.liveTranscript(session, in: dataRoot)).rows else { return known }
        let exchanges = ExchangeRuns(rows), exchange = exchanges.of(run, in: session)
        let asks = rows.filter { $0.role == "user" && exchanges.exchange($0) == exchange }
        guard asks.count == 1, let words = asks[0].content.trimmedNonEmpty else { return known }
        return "Going on because you asked for “" + PartFace.oneLine(words, limit: 90) + "”."
    }

    private static func chosenRow(_ item: DeskItem, dataRoot: URL) -> PartFace.Row? {
        if let row = TodaySource.chosenRow(item, dataRoot: dataRoot) { return row }
        guard let best = item.choice else { return nil }
        do {
            guard let chosen = try best.standing(in: dataRoot) else { return nil }
            return .init(id: "chosen", title: chosen.words, tone: chosen.stands ? .quiet : .attention,
                         open: chosen.stands ? PageFaceKey.madeLink(chosen.ref, version: chosen.version) : nil)
        } catch {
            return .init(id: "chosen", title: "Chose \(best.words). Make could not be read: \(error.localizedDescription)", tone: .attention)
        }
    }

    private static func newestWords(_ item: DeskItem) -> String? {
        guard let newest = (item.round?.newest ?? item.step?.best?.words).trimmedNonEmpty else { return nil }
        if newest.hasPrefix("/") { return (newest as NSString).lastPathComponent }
        guard case .page(_, item: let named?)? = FaceLink(newest) else { return nil }
        return PageFaceKey.madeRef(named) ?? named
    }

    @concurrent func stopWork(_ call: PartFace.Call, _ tap: PartFaces.Tap) async throws -> FaceActOutcome {
        guard tap.decided, let handle = call.args["handle"]?.stringValue,
              let item = try await DeskStore(dataRoot: dataRoot).liveState().items.first(where: { $0.handle == handle }), !item.status.isTerminal else {
            throw PartCallError(code: "stale_row", message: "This work has already ended; nothing changed.")
        }
        let session = item.workSession
        _ = try await MyQueue.handled(handle, moments: [], by: nil, admitted: nil, round: DeskRound(.stopped), store: DeskStore(dataRoot: dataRoot))
        let runs = ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).filter { $0.sessionId == session }.map(\.runId)
        if !runs.isEmpty {
            do { try await ChatCancelFlag.save(ChatCancelFlag.request(dataRoot: dataRoot, sessionId: session, runIDs: runs)) }
            catch { nativeLog("[work] the round of %@ was not told to stop: %@", handle, error.localizedDescription) }
        }
        await BodyCommands.shared.stop(in: session, dataRoot: dataRoot)
        for job in try AgentJobStore(dataRoot: dataRoot).jobs() where !job.state.isTerminal && WorkConversation.gave(job, in: session) {
            do {
                if let failure = try await tools.personTap(.init("agent.cancel", ["job": .string(job.id)]), tap).failure {
                    nativeLog("[work] %@ was not stopped: %@", job.name, failure.message)
                }
            } catch { nativeLog("[work] %@ was not stopped: %@", job.name, error.localizedDescription) }
        }
        await pages.refresh(page: "desk")
        let after = try await DeskStore(dataRoot: dataRoot).liveState().items.first { $0.handle == handle }
        let told = if let after { await WorkRound.whatStopped(after, dataRoot: dataRoot) } else { [String]() }
        return .init(words: (["Stopped. Say go on and I will."] + told).joined(separator: " "),
                     effects: .known, accepted: true)
    }
}
