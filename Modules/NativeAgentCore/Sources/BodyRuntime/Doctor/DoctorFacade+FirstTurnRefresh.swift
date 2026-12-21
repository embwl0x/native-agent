import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `DoctorFacade+FirstTurnRefresh.swift` | Keep the launch refresh armed across local completions and pending until Doctor measures the first eligible turn |

@MainActor
extension DoctorFacade {
    private static var firstTurnObserver: NotificationCenter.ObservationToken?
    private static var didRunFirstTurnRefresh = false
    private static var firstTurnRefreshTask: Task<Void, Never>?
    private static var firstTurnDisarmed = false
    private static var firstTurnPending: (@Sendable () async -> LoopTickOutcome)?

    public static func armFirstTurnRefresh(run: @escaping @Sendable () async -> LoopTickOutcome) {
        guard firstTurnObserver == nil, !didRunFirstTurnRefresh, !firstTurnDisarmed else { return }
        firstTurnObserver = NotificationCenter.default.addObserver(for: TurnTracePersistLane.TerminalPersisted.self) { message in
            guard !message.completedWithoutProvider else { return }
            await fireFirstTurnRefresh(run: run)
        }
    }

    public static func disarmFirstTurnRefresh() {
        firstTurnDisarmed = true
        firstTurnPending = nil
        if let firstTurnObserver { NotificationCenter.default.removeObserver(firstTurnObserver) }
        firstTurnObserver = nil
        firstTurnRefreshTask?.cancel()
    }

    private static func fireFirstTurnRefresh(run: @escaping @Sendable () async -> LoopTickOutcome) {
        guard !didRunFirstTurnRefresh, !firstTurnDisarmed else { return }
        didRunFirstTurnRefresh = true
        if let firstTurnObserver { NotificationCenter.default.removeObserver(firstTurnObserver) }
        firstTurnObserver = nil
        firstTurnPending = run
        releaseFirstTurnRefresh()
    }

    static func includePendingFirstTurn(dataRoot: URL) -> Bool {
        guard firstTurnPending != nil, firstTurnRefreshTask == nil, !firstTurnDisarmed else { return false }
        let doctor = NativeAgentEngine.live.doctor
        guard doctor.dataRoot == dataRoot, doctor.isRunning else { return false }
        doctor.includesFirstTurn = true
        return true
    }

    func finishFirstTurnRefresh(saved: Bool) {
        guard includesFirstTurn else { Self.releaseFirstTurnRefresh(); return }
        includesFirstTurn = false
        if saved { Self.firstTurnPending = nil }
    }

    private static func releaseFirstTurnRefresh() {
        guard let run = firstTurnPending, firstTurnRefreshTask == nil, !firstTurnDisarmed,
              !NativeAgentEngine.live.doctor.isRunning else { return }
        firstTurnRefreshTask = Task.detached(priority: .utility) {
            let coverage = await refreshFirstTurn(run: run)
            await retireFirstTurnRefresh(coverage)
        }
    }

    private enum FirstTurnCoverage: Sendable { case covered, refused, uncovered }

    private static func retireFirstTurnRefresh(_ coverage: FirstTurnCoverage) {
        firstTurnRefreshTask = nil
        switch coverage {
        case .covered: firstTurnPending = nil
        case .refused: releaseFirstTurnRefresh()
        case .uncovered: break
        }
    }

    nonisolated private static func refreshFirstTurn(run: @escaping @Sendable () async -> LoopTickOutcome) async -> FirstTurnCoverage {
        guard !Task.isCancelled else { return .covered }
        let outcome = await run()
        guard !Task.isCancelled else { return .covered }
        switch outcome {
        case .completed: return .covered
        case .skipped(_, _, .busy): return .refused
        case .failed(let error):
            FileHandle.standardError.write(
                Data("DoctorFirstTurnRefresh: refresh failed: \(error)\n".utf8)
            )
            return .uncovered
        case .skipped: return .uncovered
        }
    }
}
