import NativeAgentShared
import Foundation
import MacNerves
// Blueprint: | `AgentScreen+MacRoom.swift` | Read and render the Mac body room |

extension AgentScreen {
    static func friendly(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let calendar = Calendar.current
        formatter.dateFormat = "h:mm a"
        let time = formatter.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return "today " + time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "yesterday " + time }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "tomorrow " + time }
        if abs(now.timeIntervalSince(date)) < 6 * 86400 { formatter.dateFormat = "EEE"; return formatter.string(from: date) + " " + time }
        formatter.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MMM d" : "MMM d yyyy"
        return formatter.string(from: date)
    }


    static func macFront(_ person: String, room: (value: MacRoom, at: Date), now: Date) -> [String] {
        let observed = "Room last observed " + friendly(room.at, now: now)
        guard room.value.readable else { return ["Mac screen session unavailable; restore session access before reading it again.", observed] }
        guard room.value.onConsole else { return ["Another macOS session is active; this session's front app is not a current screen reading.", observed] }
        if room.value.locked {
            let prompt = MacScreenLock.passwordPromptObservedAt.map { "Password prompt last observed " + NativeTimestampFormat.plainZulu($0) }
                ?? "Password prompt unknown"
            return ["\(person)'s screen: covered", observed, prompt]
        }
        return ["\(person)'s front: " + clip(room.value.front ?? "unknown", 40), observed]
    }

    static func macRoom(bodyField: BodyField?, dataRoot: URL, person: String, now: Date) async -> String {
        let room: (value: MacRoom, at: Date), windows: [MacRoomWindow]
        do {
            let body = try BodyField.require(bodyField)
            room = try await body.macRoom(dataRoot)
            windows = try await body.recentWindows(dataRoot)
        } catch { return screen(["MAC", "unavailable"], [[nameFailure(error)]], verbs: []) }
        let names = room.value.running
        var rows: [String] = [], row = ""
        for name in names.prefix(24) {
            if !row.isEmpty, row.count + name.count > 64 { rows.append(row + ","); row = "" }
            row += (row.isEmpty ? "" : ", ") + name
        }
        if !row.isEmpty { rows.append(row + (names.count > 24 ? " +\(names.count - 24) more" : "")) }
        let mine = windows.map { window in
            pad(clip(window.app, 24), 14) + ([window.kind, window.readout.map { "reads " + clip($0, 24) }].compactMap { $0 }
                + ["\(age(now.timeIntervalSince1970 - window.at)) ago"]).joined(separator: " · ")
        }
        return screen(["MAC"] + macFront(person, room: room, now: now),
            [section("APPS I ACTED IN", mine.isEmpty ? ["none in the last 4 hours"] : mine), section("RUNNING", rows)],
            verbs: [("mac.look <app>", "read that app's window where it sits"), ("mac.go <app>", "open that app behind; front:true brings it forward")])
    }
}
