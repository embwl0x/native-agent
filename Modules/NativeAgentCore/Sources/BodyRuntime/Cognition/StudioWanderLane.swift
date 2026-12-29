import DeskCore
import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `StudioWanderLane.swift` | Whether an hour is possible, hours taken in the user's day and when a thought last opened on each care |

enum StudioWanderLane {
    static func resolveInstallation(dataRoot: URL) -> Bool {
        OwnWork.current != .off && !NativeAgentPublicSafety.shouldForceNeutralOrganism(dataRoot: dataRoot)
    }

    struct Taken: Sendable {
        let day: DateInterval
        var today = 0
        var hour: Date?
        var opened: [String: Date] = [:]
        let checking: String?
        var claimed = false

        mutating func note(_ thought: Thought, at: Date, spent: Bool) {
            if let checking, thought.isHour, thought.happenings.contains(checking) { claimed = true }
            if spent, thought.isHour {
                hour = max(hour ?? at, at)
                if at >= day.start && at < day.end { today += 1 }
            }
            if let node = thought.node { opened[node] = max(opened[node] ?? at, at) }
        }
    }

    static func taken(dataRoot: URL, now: Date, checking offer: String? = nil) async throws -> Taken {
        guard let day = Calendar.current.dateInterval(of: .day, for: now) else { throw CocoaError(.coderReadCorrupt) }
        var taken = Taken(day: day, checking: offer)
        let open = try await Attention.openBatches(on: Attention.stream, dataRoot: dataRoot)
        var history = try await Attention.thoughtHistory(dataRoot: dataRoot, now: now)
        let limited = OwnWork.current != .whenever
        if limited, history.experiences.count + history.unreadable.count >= Attention.thoughtRecordLimit,
           history.experiences.first.map({ $0.at >= NativeTimestampFormat.fractionalZulu(day.start) }) != false {
            history = try await ExperienceStore.at(dataRoot).born(kinds: [.thought], after: day.start.addingTimeInterval(-1), limit: .max)
        }
        if limited, history.unreadable.contains(where: { row in
            guard let at = NativeTimestampFormat.parseISO8601FractionalFirst(row.at) else { return true }
            return at >= day.start && at < day.end
        }) { throw CocoaError(.coderReadCorrupt) }
        let settled = Set(history.experiences.map(\.id))
        if let offer, settled.contains(MindStream.thoughtID(offer)) { taken.claimed = true }
        for experience in history.experiences where experience.outcome?.thought != .failed {
            guard let thought = experience.thought, let at = NativeTimestampFormat.parseISO8601FractionalFirst(experience.at) else {
                if limited { throw CocoaError(.coderReadCorrupt) }
                continue
            }
            taken.note(thought, at: at, spent: experience.outcome?.thought?.isEvidence == true)
        }
        for state in open where state.batch.deliveryID.hasPrefix("thought:") && !settled.contains(state.batch.deliveryID) {
            let run = try MindStream.thoughtRun(state.batch)
            taken.note(run.thought, at: run.startedAt, spent: true)
        }
        return taken
    }
}
