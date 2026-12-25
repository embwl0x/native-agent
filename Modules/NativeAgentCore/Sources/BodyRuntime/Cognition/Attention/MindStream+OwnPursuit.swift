import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `MindStream+OwnPursuit.swift` | What a thought about a care says of its own thing: the open one and what it waits on, or the offer of a new one when the user has not refused one; and the one an hour goes back to |

extension MindStream {
    static func ownInHand(dataRoot: URL) async throws -> (cares: [UUID], going: Bool)? {
        guard OwnWork.current != .off, await UnattendedWork.allowed(dataRoot: dataRoot) else { return nil }
        let state = try await DeskStore(dataRoot: dataRoot).liveState()
        guard let piece = try await WorkInHand.forHour(state, dataRoot: dataRoot), piece.standing.canTakeHour,
              let item = state.items.first(where: { $0.handle == piece.handle }), item.isOwnWork else { return nil }
        return (item.cares, piece.standing == .going)
    }

    static func pursuitLine(citing cares: Set<UUID>, dataRoot: URL) async -> (words: String, offers: Bool)? {
        let state: DeskState
        do { state = try await DeskStore(dataRoot: dataRoot).liveState() }
        catch {
            nativeLog("MindStream: the Desk could not be read, so this thought says nothing of pursuits: %@", error.localizedDescription)
            return nil
        }
        let cited = DeskStore.agentPursuits(citing: Set(cares.map(\.uuidString)), in: state)
        let open = cited.filter { !$0.status.isTerminal }
        if !open.isEmpty { return (open.map { " " + held($0, in: state, dataRoot: dataRoot) }.joined(), false) }
        guard OwnWork.current != .off, !cited.contains(where: \.refusedByUser) else { return nil }
        return (" For work of your own over time, queue.add {text: <first step>, pursuit: {title, why}, aim: {met, against, unless}}. "
            + "Needs unattended work allowed and no untrusted steering.", true)
    }

    private static func named(_ item: DeskItem, dataRoot: URL) -> String {
        let title = item.isPursuit ? item.plainTitle : item.step?.title(dataRoot: dataRoot).trimmedNonEmpty ?? item.plainTitle
        return "\u{201C}" + (title.count > 120 ? String(title.prefix(119)) + "\u{2026}" : title) + "\u{201D}"
    }

    private static func held(_ pursuit: DeskItem, in state: DeskState, dataRoot: URL) -> String {
        func waits(_ item: DeskItem) -> String {
            DeskNextMove(item, in: state, dataRoot: dataRoot).comesBack(MyQueue.entry(item), handoff: DeskWaitReading.handoff(dataRoot)) ?? "nothing you named"
        }
        let steps = state.items.filter { $0.laneOf == pursuit.handle }
        var line = "Pursuit: desk." + pursuit.alias + " " + named(pursuit, dataRoot: dataRoot) + "."
        if let rest = OwnWork.rest(pursuit) { return line + " " + rest + "." }
        if let done = steps.filter({ $0.status == .done }).max(by: { ($0.closedAt ?? "") < ($1.closedAt ?? "") }) {
            line += " Its last finished step: " + named(done, dataRoot: dataRoot)
                + (done.closedAt.flatMap(DeskClock.parseISO).map { ", " + MyQueue.shown($0) } ?? "") + "."
        }
        let live = steps.filter { !$0.status.isTerminal }
        return line + (live.isEmpty ? " It waits on: " + waits(pursuit) + "."
            : live.prefix(2).map { " Its open step, desk." + $0.alias + " " + named($0, dataRoot: dataRoot) + ", waits on: " + waits($0) + "." }.joined())
    }
}
