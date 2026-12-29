import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskRoom.swift` | Exact joint feasibility, one witness, supported alternatives, spare amounts and a conflicting set of open Desk steps |

package enum DeskRoom {
    package static let maximumNeeds = 8
    package static let maximumChoices = 32
    package static let maximumBusy = 512

    package struct Need: Sendable {
        package let owner: String
        package let key: String
        package let after: String?
        package let choices: [Choice]

        package init(owner: String, key: String, after: String?, choices: [Choice]) {
            self.owner = owner
            self.key = key
            self.after = after
            self.choices = choices
        }

        package var name: String { owner + "/" + key }
    }

    package enum Choice: Sendable, Equatable {
        case time(start: Date, end: Date, minutes: Int)
        case amount(pool: String, take: Int, capacity: Int)
    }

    package struct Answer: Sendable {
        package let needs: [Need]
        package var way: [String] = []
        package var supported: [Set<Int>]
        package var spare: [String: Int] = [:]
        package var conflict: [String] = []
        package var windowsNeeded: [String] = []
        package var windowsSpare: [String] = []
        package var fits: Bool { !way.isEmpty || needs.isEmpty }

        package var line: String {
            guard fits else { return "No joint fit for " + conflict.joined(separator: ", ") + "." }
            guard !needs.isEmpty else { return "No open needs here." }
            var parts = ["One way to fit everything is " + way.joined(separator: ", ")]
            for (i, need) in needs.enumerated() where need.choices.count > 1 {
                let options = supported[i].sorted().map { "#\($0 + 1)" }.joined(separator: ",")
                let kind = supported[i].count == 1 ? "only " : "can use "
                parts.append(need.name + " " + kind + options)
            }
            if !windowsNeeded.isEmpty { parts.append("Can’t give away " + windowsNeeded.joined(separator: ", ")) }
            if !windowsSpare.isEmpty { parts.append("Spare one at a time " + windowsSpare.joined(separator: ", ")) }
            for pool in spare.keys.sorted() {
                if let amount = spare[pool] { parts.append("\(pool) can spare \(amount) on its own") }
            }
            return parts.joined(separator: ". ") + "."
        }
    }

    package static func solve(_ needs: [Need], busy: [DateInterval], now: Date) -> Answer? {
        guard needs.count <= maximumNeeds, needs.reduce(0, { $0 + $1.choices.count }) <= maximumChoices,
              busy.count <= maximumBusy, busy.allSatisfy({ $0.duration > 0 }) else { return nil }
        var capacity: [String: Int] = [:]
        for need in needs {
            for choice in need.choices {
                if case let .amount(pool, take, size) = choice {
                    guard take > 0, size >= 0, capacity[pool] == nil || capacity[pool] == size else { return nil }
                    capacity[pool] = size
                }
            }
        }
        var search = Search(now: now, busy: busy.sorted { $0.start < $1.start })
        guard var answer = search.run(needs, capacity: capacity, first: false) else { return nil }
        if !answer.fits {
            var core = needs
            for original in needs {
                guard let drop = core.first(where: { $0.name == original.name }) else { continue }
                let smaller = core.compactMap { need -> Need? in
                    if need.name == drop.name { return nil }
                    guard need.owner == drop.owner, need.after == drop.key else { return need }
                    return Need(owner: need.owner, key: need.key, after: drop.after, choices: need.choices)
                }
                guard let test = search.run(smaller, capacity: capacity, first: true) else { return nil }
                if !test.fits { core = smaller }
            }
            answer.conflict = core.map(\.name)
        } else {
            var checked = [DateInterval: Bool]()
            let original = search.busy
            for (i, need) in needs.enumerated() {
                for index in answer.supported[i].sorted() {
                    guard case let .time(start, end, _) = need.choices[index] else { continue }
                    let window = DateInterval(start: start, end: end)
                    if checked[window] == nil {
                        search.busy = (original + [window]).sorted { $0.start < $1.start }
                        guard let test = search.run(needs, capacity: capacity, first: true) else { return nil }
                        checked[window] = test.fits
                    }
                    let label = need.name + (need.choices.count > 1 ? "#\(index + 1)" : "")
                    if checked[window] == true { answer.windowsSpare.append(label) }
                    else { answer.windowsNeeded.append(label) }
                }
            }
        }
        return answer
    }

    private struct Search {
        let now: Date
        var busy: [DateInterval]
        var left = 100_000
        var selected: [Int] = []
        var starts: [Int: Date] = [:]

        mutating func run(_ needs: [Need], capacity: [String: Int], first: Bool) -> Answer? {
            var answer = Answer(needs: needs, supported: Array(repeating: [], count: needs.count))
            selected = Array(repeating: 0, count: needs.count)
            choose(0, remaining: capacity, answer: &answer, first: first)
            return left < 0 || Task.isCancelled ? nil : answer
        }

        mutating func choose(_ index: Int, remaining: [String: Int], answer: inout Answer, first: Bool) {
            left -= 1
            guard left >= 0, !Task.isCancelled else { return }
            if index < answer.needs.count {
                let choices = answer.needs[index].choices
                for (i, choice) in choices.enumerated() {
                    var rest = remaining
                    if case let .amount(pool, take, _) = choice {
                        guard let available = rest[pool], available >= take else { continue }
                        rest[pool] = available - take
                    }
                    selected[index] = i
                    choose(index + 1, remaining: rest, answer: &answer, first: first)
                    if left < 0 || first && answer.fits { return }
                }
                return
            }
            starts.removeAll(keepingCapacity: true)
            guard arrange(answer.needs, after: now, done: []) else { return }
            for (i, option) in selected.enumerated() { answer.supported[i].insert(option) }
            for (key, count) in remaining { answer.spare[key] = max(count, answer.spare[key] ?? 0) }
            guard answer.way.isEmpty else { return }
            for (i, need) in answer.needs.enumerated() {
                let option = selected[i]
                let label = need.name + (need.choices.count == 1 ? "" : "#\(option + 1)")
                switch need.choices[option] {
                case .time(_, _, let minutes):
                    if let date = starts[i] {
                        let time = date.timeIntervalSince1970.rounded() == date.timeIntervalSince1970
                            ? NativeTimestampFormat.zoned(date, in: .current) : NativeTimestampFormat.localInstant(DeskClock.nowISO(date), in: .current)
                        answer.way.append("\(label) at \(time) for \(minutes) min")
                    }
                case let .amount(pool, take, _): answer.way.append("\(label) takes \(take) \(pool)")
                }
            }
        }

        mutating func arrange(_ needs: [Need], after cursor: Date, done: Set<Int>) -> Bool {
            left -= 1
            guard left >= 0, !Task.isCancelled else { return false }
            if done.count == needs.count { return true }
            for i in needs.indices where !done.contains(i) {
                let need = needs[i]
                if let prior = need.after, !done.contains(where: { needs[$0].owner == need.owner && needs[$0].key == prior }) { continue }
                var next = done
                next.insert(i)
                switch need.choices[selected[i]] {
                case .amount:
                    return arrange(needs, after: cursor, done: next)
                case let .time(start, end, minutes):
                    var at = max(start, cursor)
                    let duration = Double(minutes) * 60
                    for interval in busy {
                        left -= 1
                        guard left >= 0 else { return false }
                        if interval.start >= at.addingTimeInterval(duration) { break }
                        at = max(interval.end, at)
                    }
                    let finish = at.addingTimeInterval(duration)
                    guard finish <= end else { continue }
                    starts[i] = at
                    if arrange(needs, after: finish, done: next) { return true }
                    if left < 0 { return false }
                }
            }
            return false
        }
    }
}
