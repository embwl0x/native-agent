import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `QueueSourceTime+Calendar.swift` | Compare the time being offered or just booked with the other ways to keep the user's promises |

extension QueueSourceTime {
    struct CalendarQuestion: Sendable {
        let audience: Audience
        let entries: [MyQueue.Entry]
        let before: Room?
        let writing: Bool
        let filtered: Bool

        @concurrent static func ask(tool: String, input: [String: JSONValue], turn: Turn, root: URL) async -> Self? {
            let writing = tool != "mac_calendar_free_busy"
            guard !writing || tool == "mac_calendar_create_event"
                || tool == "mac_calendar_modify_event" && (input["start"] != nil || input["end"] != nil),
                let audience = Audience(turn, root: root) else { return nil }
            guard let state = try? await DeskStore(dataRoot: root).liveState(), DeskStore(dataRoot: root).roomReadIsComplete else {
                return Self(audience: audience, entries: [], before: nil, writing: writing, filtered: false)
            }
            let entries = DeskRoom.open(state.items, at: Date()).filter { audience.sees($0.step) }
            guard entries.contains(where: { entry in
                guard let raw = entry.step.needs, let declaration = DeskRoom.Declaration(raw) else { return true }
                return declaration.hasTime
            }) else { return nil }
            let filtered = input["calendar_ids"]?.arrayValue?.isEmpty == false
            let before = writing ? await readRoom(entries, root: root) : nil
            return Self(audience: audience, entries: entries, before: before, writing: writing, filtered: filtered)
        }

        @concurrent func answering(_ result: JSONValue, turn: Turn, root: URL) async -> JSONValue {
            guard case .object(var fields) = result, fields["status"] == .string("completed"),
                  Audience(turn, root: root) == audience else { return result }
            let line = await consequence(fields, root: root)
            guard let line, Audience(turn, root: root) == audience else { return result }
            fields["room"] = .string(line)
            return .object(fields)
        }

        private func consequence(_ fields: [String: JSONValue], root: URL) async -> String? {
            guard !entries.isEmpty, !filtered else { return unknownRoom }
            guard let room = await readRoom(entries, root: root),
                  let state = try? await DeskStore(dataRoot: root).liveState(),
                  DeskStore(dataRoot: root).roomReadIsComplete,
                  scope(DeskRoom.open(state.items, at: Date()).filter { audience.sees($0.step) }) == room.scope else { return unknownRoom }
            if writing {
                guard let before, before.scope == room.scope else { return unknownRoom }
                if !before.calendarIDs.isEmpty, !room.calendarIDs.isEmpty, before.calendarIDs != room.calendarIDs { return unknownRoom }
                guard before.answer.fits, !room.answer.fits else { return nil }
                return "The open needs fit before this change. " + room.cause
            }
            guard let start = fields["range_start"]?.stringValue.flatMap(DeskClock.parseISO),
                  let end = fields["range_end"]?.stringValue.flatMap(DeskClock.parseISO), start < end else { return unknownRoom }
            guard room.windows.contains(where: { $0.start < end && $0.end > start }) else { return nil }
            guard let calendars = fields["calendars"]?.arrayValue, !calendars.isEmpty,
                  Set(calendars.compactMap { $0.objectValue?["id"]?.stringValue }) == room.calendarIDs,
                  calendars.allSatisfy({ row in
                      let state = row.objectValue?["availability"]?.stringValue
                      return state == "free" || state == "busy"
                  }) else { return unknownRoom }
            let asked = DateInterval(start: start, end: end)
            guard room.agrees(with: calendars, during: asked) else { return unknownRoom }
            guard room.answer.fits else { return "Already short. " + room.answer.line }
            guard let remaining = DeskRoom.solve(room.answer.needs, busy: room.busy + [asked], now: room.now) else { return unknownRoom }
            if remaining.fits {
                guard remaining.supported != room.answer.supported || remaining.way != room.answer.way
                    || remaining.spare != room.answer.spare || remaining.windowsNeeded != room.answer.windowsNeeded else { return nil }
                return "If used for something else, the open needs still fit. " + remaining.line
            }
            let names = remaining.conflict.joined(separator: ", ")
            let cost = "Using this window for something else closes the last way for \(names)."
            guard let a = room.windows.map(\.start).min(), let b = room.windows.map(\.end).max(),
                  let minutes = Int(exactly: asked.duration / 60), minutes > 0 else { return cost }
            let other = DeskRoom.Need(owner: "other", key: "time", after: nil, choices: [.time(start: a, end: b, minutes: minutes)])
            guard let moved = DeskRoom.solve(room.answer.needs + [other], busy: room.busy, now: room.now), moved.fits else { return cost }
            return cost + " " + moved.line
        }
    }
}

extension QueueSourceTime.Room {
    fileprivate func agrees(with calendars: [JSONValue], during asked: DateInterval) -> Bool {
        guard let first = windows.map(\.start).min(), let last = windows.map(\.end).max() else { return false }
        let start = max(asked.start, first), end = min(asked.end, last)
        func clipped(_ interval: DateInterval) -> DateInterval? {
            let a = max(interval.start, start), b = min(interval.end, end)
            return b > a ? DateInterval(start: a, end: b) : nil
        }
        var seen = [DateInterval]()
        for row in calendars {
            guard let intervals = row.objectValue?["intervals"]?.arrayValue else { return false }
            for interval in intervals {
                guard let fields = interval.objectValue,
                      let a = fields["start_at"]?.stringValue.flatMap(DeskClock.parseISO),
                      let b = fields["end_at"]?.stringValue.flatMap(DeskClock.parseISO), a < b else { return false }
                if let value = clipped(DateInterval(start: a, end: b)) { seen.append(value) }
            }
        }
        return seen.sorted() == busy.compactMap(clipped).sorted()
    }
}
