import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `SessionStrand+Weave.swift` | `Weave`: moments in one order that later turns only add to. An exchange of the room's own, and at the user's doors one from another of them, stands where it opened; every other moment stands where it settled. A room that is not the user's keeps other rooms' moments inside its reach and holds where they begin (`BesideWindow`) until they outgrow it |

extension SessionStrand {
    struct Unit: Sendable {
        let conversation: String
        let index: Int
        let rows: [HistoryChatMessage]
        var runs: Set<String> = []
        var at: Date
        var opened: Date? = nil
        let settled: Date
        var calls: [HistoryChatMessage]? = nil

        var width: Int { get throws { try rows.reduce(0) { try $0 + (SessionHistoryPromptRenderer.renderable($1)?.width ?? 0) } } }

        static func inOrder(_ units: [Unit]) -> [Unit] {
            units.sorted { ($0.at, $0.conversation, $0.index) < ($1.at, $1.conversation, $1.index) }
        }
    }

    struct Weave {
        private var units: [Unit]
        private let ownCount: Int
        private let wholly: Bool
        let ownEnd: Date
        private(set) var runs: Set<String>
        private var uncounted: [Range<Int>]
        private var counted = 0
        private let reach: Int

        init(own room: SettledMoment.Room, in conversation: String, holding known: Set<String>, reaching wholly: Bool) {
            units = Self.ownUnits(room, in: conversation)
            ownCount = units.count
            self.wholly = wholly
            ownEnd = units.last?.settled ?? .distantPast
            runs = known
            uncounted = wholly ? [units.indices] : []
            reach = wholly ? SessionStrand.reach : SessionStrand.besideReach
        }

        var rows: [HistoryChatMessage] { Unit.inOrder(units).flatMap(\.rows) }
        var beside: [Unit] { Unit.inOrder(Array(units[ownCount...])) }

        mutating func reaches(_ member: Member) throws -> Bool {
            for i in uncounted.indices {
                while counted < reach, let index = uncounted[i].last, units[index].at > member.at {
                    uncounted[i] = uncounted[i].lowerBound..<index
                    counted += try units[index].width
                }
            }
            uncounted.removeAll(where: \.isEmpty)
            return counted < reach
        }

        mutating func take(_ taken: [Unit]) {
            for unit in taken { runs.formUnion(unit.runs) }
            uncounted.append(units.count..<units.count + taken.count)
            units += Unit.inOrder(wholly ? taken.map { unit in
                var unit = unit
                unit.at = unit.opened ?? unit.at
                return unit
            } : taken)
        }

        mutating func keep(from start: Date?) {
            guard let start else { return }
            units = Array(units[..<ownCount]) + units[ownCount...].filter { $0.at >= start }
        }

        private static func ownUnits(_ room: SettledMoment.Room, in conversation: String) -> [Unit] {
            let rows = room.rows, dates = SettledMoment.dates(of: rows), runs = rows.map { room.exchanges.exchange($0) }
            var units: [Unit] = [], start = 0, at = Date.distantPast, end = Date.distantPast
            func close(_ next: Int) {
                guard next > start else { return }
                if start == 0 || runs[start] == nil || runs[start] != runs[start - 1] { at = max(at, dates[start]) }
                end = dates[start..<next].reduce(end, max)
                units.append(Unit(conversation: conversation, index: start, rows: Array(rows[start..<next]), at: at, settled: end))
                start = next
            }
            for index in rows.indices.dropFirst() where runs[index] != runs[index - 1] || rows[index].replayShape.role == "user" { close(index) }
            close(rows.count)
            return units
        }
    }

    enum BesideWindow {
        private static let starts = Mutex<[String: Date]>([:])

        static func start(of room: String, dataRoot: URL, units: [Unit]) throws -> Date? {
            let key = dataRoot.standardizedFileURL.path + "\u{1F}" + room
            func width(from start: Date) throws -> Int { try units.filter { $0.at >= start }.reduce(0) { try $0 + $1.width } }
            func newest(within reach: Int) throws -> Date? {
                var width = 0, start: Date?
                for unit in units.reversed() {
                    width += try unit.width
                    if let start, width > reach { return start }
                    start = unit.at
                }
                return start
            }
            guard var start = starts.withLock({ $0[key] }) ?? units.first?.at else { return nil }
            if try width(from: start) > SessionStrand.besideReach { start = try newest(within: SessionStrand.besideReach / 2) ?? start }
            starts.withLock { $0[key] = start }
            return start
        }
    }
}
