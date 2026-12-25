import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopScheduler+Health.swift` | What stands wrong with the loops and the organs in memory, told to the readers of faults when it moves and never on a healthy tick |

struct LoopIllness: Equatable, Sendable {
    let error: String?
    let ticks: Int
    let unavailable: String?
    let late: Bool
}

extension LoopScheduler {
    func tellHealth(_ now: Date = Date()) {
        let ill = states.compactMapValues { state -> LoopIllness? in
            let unavailable: String? = if case .skipped(let reason, _, .unavailable)? = state.lastOutcome { reason } else { nil }
            let late = if let period = loops[state.loopId]?.loop.wake.period, let next = state.nextTickAt {
                now.timeIntervalSince(next) > LoopStatus.overdueTolerance(period: period)
            } else { false }
            guard state.lastError != nil || unavailable != nil || late else { return nil }
            return LoopIllness(error: state.lastError, ticks: state.lastError == nil ? 0 : state.tickCount, unavailable: unavailable, late: late)
        }
        guard ill != toldIll else { return }
        toldIll = ill
        Fault.moved(.doctor)
    }

    func tellBody(_ now: Date = Date()) {
        let deviations = beatReading.rings.reduce(into: [String: OrganRecord.Deviation]()) { told, ring in
            guard let deviation = OrganRecord(organ: ring.key, beats: ring.value.map(\.pulse))?.deviation(now: now, launchedAt: launchedAt ?? now),
                  deviation.kind == .failed || deviation.kind == .stuck else { return }
            told[ring.key] = deviation
        }
        guard deviations != toldDeviations else { return }
        toldDeviations = deviations
        Fault.moved(.mind)
    }
}
