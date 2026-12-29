import DeskCore
@unsafe @preconcurrency import EventKit
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `QueueSourceTime+Room.swift` | Resolve the visible promises together against complete Calendar coverage, without asking for access or saving an assignment |

extension QueueSourceTime {
    static let unknownRoom = "I don’t know whether the open needs fit together."

    struct Audience: Equatable, Sendable {
        let session: String
        let across: Bool

        init?(_ turn: Turn, root: URL) {
            guard turn.doorPreview == nil, turn.partID == nil, !turn.reach.isCode, !turn.looksFresh, !turn.untrustedSteering, !turn.ownWork,
                  turn.peerSteering?.checkpointSources.isEmpty != false, turn.execution?.transcriptRowKind == nil,
                  let session = turn.verifiedSessionID, let surface = turn.envelope?.surface,
                  TurnRunner.isUsersTurn(surface: surface, sessionId: session, dataRoot: root, turn: turn),
                  (try? TurnEngine.livedRecallAllowed(root: root, sessionID: session, turn: turn)) == true,
                  SessionConversation.kind(session, dataRoot: root)?.isPersonConversation == true,
                  let across = try? MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: root) else { return nil }
            self.session = session
            self.across = across
        }

        func sees(_ step: DeskStep) -> Bool {
            step.owedToPerson && step.peers.isEmpty && step.elevated.isEmpty && (across || step.session == session)
        }
    }

    struct Room: Sendable {
        let scope: String
        let now: Date
        let answer: DeskRoom.Answer
        let calendarIDs: Set<String>
        let busy: [DateInterval]
        let windows: [DateInterval]

        var cause: String {
            let names = Set(answer.conflict)
            var facts: [String] = []
            for need in answer.needs where names.contains(need.name) {
                for case let .time(start, end, _) in need.choices {
                    let a = NativeTimestampFormat.zoned(start, in: .current)
                    let b = NativeTimestampFormat.zoned(end, in: .current)
                    let intervals = busy.filter { $0.start < end && $0.end > start }
                    let first = intervals.first.map {
                        " overlaps busy time \(NativeTimestampFormat.zoned($0.start, in: .current))–\(NativeTimestampFormat.zoned($0.end, in: .current))"
                    } ?? ""
                    facts.append("\(need.name) \(a)–\(b)" + first)
                    if facts.count == 3 { break }
                }
                if facts.count >= 3 { break }
            }
            return answer.line + " Calendar now shows " + facts.joined(separator: ", ") + "."
        }
    }

    static func sources(_ declaration: DeskRoom.Declaration, root: URL) async throws -> [Source] {
        var sources = [Source]()
        for request in declaration.requests {
            try Task.checkCancellation()
            var source = try await bind(request, field: "needs", dataRoot: root).source
            source.title = ""
            sources.append(source)
        }
        return sources
    }

    static func visible(_ entries: [MyQueue.Entry], root: URL) -> Bool {
        for session in Set(entries.map(\.step.session)) {
            guard let session, (try? SessionConversation.checkedKind(session, dataRoot: root, includingArchived: true))?.isPersonConversation == true,
                  (try? SessionConversation.checkedIsHelper(session, dataRoot: root, includingArchived: true)) == false else { return false }
        }
        return true
    }

    static func scope(_ entries: [MyQueue.Entry]) -> String? {
        let rows = entries.map { entry in
            let occurrences: [JSONValue] = entry.step.needSources.map { source in
                .array([.string(source.calendar), .string(source.id), .string(source.occurrence ?? ""), .string(source.external ?? "")])
            }
            return JSONValue.array([.string(entry.item.handle), .string(entry.step.session ?? ""), entry.step.needs ?? .null, .array(occurrences)])
        }
        return try? JSONValue.array(rows).serializedSHA256()
    }

    @concurrent static func readRoom(_ entries: [MyQueue.Entry], root: URL, extra: JSONValue? = nil) async -> Room? {
        guard DeskStore(dataRoot: root).roomReadIsComplete, entries.count <= DeskRoom.maximumNeeds, visible(entries, root: root), let scope = QueueSourceTime.scope(entries) else { return nil }
        var rows: [(String, DeskRoom.Declaration, [Source])] = []
        for entry in entries {
            guard entry.step.canRun, entry.step.needSourceIssue == nil, let raw = entry.step.needs, let declaration = DeskRoom.Declaration(raw) else { return nil }
            rows.append((entry.name, declaration, entry.step.needSources))
        }
        if let extra, extra != .array([]) {
            guard let declaration = DeskRoom.Declaration(extra), let bound = try? await sources(declaration, root: root) else { return nil }
            rows.append(("what_if", declaration, bound))
        }
        guard rows.reduce(0, { $0 + $1.1.count }) <= DeskRoom.maximumNeeds,
              rows.reduce(0, { $0 + $1.1.choiceCount }) <= DeskRoom.maximumChoices else { return nil }
        let timed = rows.contains { $0.1.hasTime }
        guard !timed || allowed(.start, root: root) else { return nil }
        let store = timed ? EKEventStore() : nil
        var needs: [DeskRoom.Need] = []
        for (name, declaration, sources) in rows {
            guard sources.count == declaration.requests.count else { return nil }
            var dates = [Date]()
            for (request, source) in zip(declaration.requests, sources) {
                guard let store, request.edge == source.edge, request.id == source.id, request.minutes == source.minutes,
                      !source.released, source.lost == nil, !Task.isCancelled,
                      case .known(let binding) = lookup(source, previous: request.occurrence ?? source.saved, store: store) else { return nil }
                dates.append(binding.date)
            }
            guard let local = declaration.resolved(owner: name, dates: dates) else { return nil }
            needs += local
        }
        let now = Date()
        var windows = [DateInterval]()
        for need in needs {
            for case let .time(start, end, _) in need.choices where end > max(now, start) {
                windows.append(DateInterval(start: max(start, now), end: end))
            }
        }
        var calendarIDs = Set<String>()
        var busy = [DateInterval]()
        if let store, let start = windows.map(\.start).min(), let end = windows.map(\.end).max() {
            guard end.timeIntervalSince(start) <= 31 * 86_400 else { return nil }
            let calendars = store.calendars(for: .event)
            guard !calendars.isEmpty else { return nil }
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
            let events = store.events(matching: predicate)
            for event in events where LocalPIMConnectorActions.countsForAvailability(event) {
                guard !Task.isCancelled, busy.count < DeskRoom.maximumBusy,
                      LocalPIMConnectorActions.eventAvailability(event.availability) != "unknown",
                      let a = event.startDate, let b = event.endDate, b > a else { return nil }
                busy.append(DateInterval(start: a, end: b))
            }
            calendarIDs = Set(calendars.map(\.calendarIdentifier))
            guard calendarIDs == Set(store.calendars(for: .event).map(\.calendarIdentifier)) else { return nil }
        }
        guard let answer = DeskRoom.solve(needs, busy: busy, now: now),
              !timed || allowed(.start, root: root) else { return nil }
        return Room(scope: scope, now: now, answer: answer, calendarIDs: calendarIDs, busy: busy, windows: windows)
    }

    @concurrent static func report(turn: Turn, root: URL, filing: MyQueue.Entry? = nil, extra: JSONValue? = nil) async -> String? {
        guard let audience = Audience(turn, root: root) else { return nil }
        if let filing, !audience.sees(filing.step) { return nil }
        guard let state = try? await DeskStore(dataRoot: root).liveState() else { return unknownRoom }
        let entries = DeskRoom.open(state.items, at: Date()).filter { audience.sees($0.step) }
        if let filing, !entries.contains(where: { $0.item.handle == filing.item.handle && $0.step.needs == filing.step.needs }) {
            return unknownRoom
        }
        guard entries.count <= DeskRoom.maximumNeeds, visible(entries, root: root), Audience(turn, root: root) == audience else { return unknownRoom }
        for entry in entries {
            guard let raw = entry.step.needs, let declaration = DeskRoom.Declaration(raw) else { return unknownRoom }
            if declaration.requests.count != entry.step.needSources.count {
                let why = entry.step.needSourceIssue ?? "I couldn’t bind the event."
                return unknownRoom + " At filing for " + entry.name + " — " + why + " Confirm its occurrence and replace needs with queue.update."
            }
        }
        let room = await readRoom(entries, root: root, extra: extra)
        guard let room, let latest = try? await DeskStore(dataRoot: root).liveState(),
              DeskStore(dataRoot: root).roomReadIsComplete,
              scope(DeskRoom.open(latest.items, at: Date()).filter { audience.sees($0.step) }) == room.scope else { return unknownRoom }
        guard Audience(turn, root: root) == audience else { return nil }
        return room.answer.line
    }

    static func lossStands(_ item: DeskItem, items: [DeskItem], root: URL) async -> Bool? {
        guard let across = try? MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: root) else { return nil }
        let open = DeskRoom.open(items, at: Date()).filter { across || $0.step.session == item.step?.session }
        guard let scope = QueueSourceTime.scope(open), scope == item.step?.room?.scope else { return false }
        guard let room = await readRoom(open, root: root),
              (try? MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: root)) == across else { return nil }
        return room.answer.conflict.contains { $0.hasPrefix("desk." + item.alias + "/") }
    }
}
