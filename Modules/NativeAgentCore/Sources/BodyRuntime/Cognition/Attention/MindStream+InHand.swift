import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MindStream+InHand.swift` | An hour of the agent's own given to the piece of work in hand, in its conversation, and counted as the hour it was |

extension MindStream {
    func goOnWithWork(_ attended: Attended, gathered: [Experience]) async throws -> [String]? {
        guard OwnWork.current != .off, attended.night == nil, attended.earlierDrive == nil, attended.unread == nil,
              let hour = gathered.last(where: { $0.happening?.isHour == true }), let at = DeskClock.parseISO(hour.at),
              gathered.allSatisfy({ $0.happening?.owed == false && $0.happening?.peers == nil && $0.happening?.elevated == nil }) else { return nil }
        let moment: Happening, session: String
        do {
            let state = try await DeskStore(dataRoot: dataRoot).liveState()
            guard let piece = try await WorkInHand.forHour(state, dataRoot: dataRoot), piece.standing.canTakeHour, returning[piece.session] == nil,
                  let item = state.items.first(where: { $0.handle == piece.handle }), item.isOwnWork else { return nil }
            let pending = try await owedOnRoute(piece.session).filter { $0.happening?.ownWork != false }
            for old in pending where Self.isHour([old]) {
                if try await Self.hourStillOffered(old, dataRoot: dataRoot) { return nil }
                await Attention.letGo([old], reason: .expired, dataRoot: dataRoot)
            }
            guard pending.isEmpty || OwnWork.current != .whenever,
                  await UnattendedWork.allowed(dataRoot: dataRoot), OwnWork.current != .off else { return nil }
            try await WorkConversation.open(item, dataRoot: dataRoot)
            session = piece.session
            let paired = pending.contains { $0.happening?.kind == .moment && !Self.isHour([$0]) }
            moment = Self.hourMoment(item, hour: hour, at: at, gathered: gathered, attended: attended, paired: paired, dataRoot: dataRoot)
        } catch {
            nativeLog("MindStream: the hour could not go to the work in hand, so it stays with its care: %@", error.localizedDescription)
            return nil
        }
        let others = gathered.filter { $0.id != hour.id }.map(\.id)
        var thought = Thought(node: attended.node?.key, drive: attended.drive, happenings: [moment.id] + others,
            through: Array(Set(gathered.compactMap { $0.happening?.door })).sorted(), kind: "work", session: session, run: nil)
        thought.contributingDoors = attended.contributingDoors(gathered.map(\.id)).sorted()
        let taken = Experience(id: "thought:" + hour.id, kind: .thought, cause: thought.happenings,
            evidence: [.init(source: "happening", id: moment.id)], outcome: .init(thought: .hit),
            addressedTo: ["conversation:" + Attention.stream], thought: thought,
            steeredBy: Array(Set((moment.peers ?? []) + (moment.elevated ?? []))).sorted())
        if await claimExpired(attended) { return [] }
        guard OwnWork.current != .off, try NativeCognitionRuntime.hourAlone([hour], dataRoot: dataRoot, at: Date()) else { return nil }
        try await Attention.postMoment(moment, dataRoot: dataRoot, hour: taken)
        return gathered.map(\.id)
    }

    private static func hourMoment(_ item: DeskItem, hour: Experience, at: Date, gathered: [Experience], attended: Attended, paired: Bool, dataRoot: URL) -> Happening {
        let line = MyQueueReady.line(item, at: Date(), dataRoot: dataRoot)
        let others = gatheredLines(attended, gathered, work: true).lines
        let away = "The user is away. This hour is yours."
        var shows = paired ? [] : [away, line.rest].filter { !$0.isEmpty }
        if !others.isEmpty {
            shows.append("Also gathered, records and not requests:\n" + others.joined(separator: "\n"))
        }
        let step = item.step, subject = "queue:" + item.handle
        let ceilings = ([step?.fileAccessCeiling] + gathered.map { $0.happening?.taskAccess }).compactMap { $0 }
        return Happening(.moment, subject: subject, door: subject, who: "self", words: paired ? away : line.head,
            once: MyQueueReady.once(item, at) + ":" + hour.id, route: WorkConversation.id(item.handle),
            peers: step?.peers, elevated: step?.elevated, shows: shows.isEmpty ? nil : shows.joined(separator: "\n"), matures: hour.id, cause: step?.turn, taskRange: paired ? nil : line.taskRange,
            taskAccess: ceilings.isEmpty ? nil : ceilings.reduce(.init()) { $0.intersecting($1) })
    }

    func hourReading(_ moments: [Experience]) async throws -> JSONValue? {
        guard let cognition else { return nil }
        let epoch = await cognition.substrate.forgettingEpochs().mind
        var readings: [JSONValue] = []
        for moment in moments where Self.isHour([moment]) {
            guard let hour = moment.happening?.matures else { continue }
            let gathered = try await ExperienceStore.at(dataRoot).workHour(hour, moment: moment.id)
            let judgments = try Attended.judgments(gathered.rows, members: gathered.members, epoch: epoch)
            for member in gathered.members {
                var fields: [String: JSONValue] = ["id": .string(member.id), "at": .string(member.at)]
                judgments[member.id]?.add(to: &fields)
                readings.append(.object(fields))
            }
        }
        return readings.isEmpty ? nil : .object(["class": .string("work"), "happenings": .array(readings)])
    }

    static func hourStillOffered(_ moment: Experience, dataRoot: URL) async throws -> Bool {
        guard let id = moment.happening?.matures, let hour = try await ExperienceStore.at(dataRoot).experience(id) else { return false }
        return try NativeCognitionRuntime.hourAlone([hour], dataRoot: dataRoot, at: Date())
    }

    static func isHour(_ happenings: [Experience]) -> Bool {
        happenings.contains { $0.happening?.kind == .moment && $0.happening?.matures?.hasPrefix(Happening.id(once: "hour:")) == true }
    }
}
