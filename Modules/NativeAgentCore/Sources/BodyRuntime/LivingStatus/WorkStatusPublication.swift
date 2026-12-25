import Foundation
import OSLog
import PersistenceCore
import NativeAgentShared
import DeskCore
import NativeAgentCore
// Blueprint: | `WorkStatusPublication.swift` | The embedded Mac widget follows the Desk and the agent's name, publishing changes to status or its expiry |

@available(macOS 27, *)
public enum WorkStatusPublication {
    @MainActor public static func start(engine: NativeAgentEngine, reload: @escaping @Sendable () -> Void) {
        Task { [desk = engine.desk, persona = engine.persona] in
            await EngineFaceProjection.watch(read: { (desk.page.board, persona.displayName) }) { board, name in
                guard let board, !name.isEmpty else { return }
                do {
                    let snapshot = status(board, name: name)
                    let url = try NativeAgentWidgetSnapshot.fileURL()
                    if FileManager.default.fileExists(atPath: url.path) {
                        do {
                            let previous = try NativeAgentWidgetSnapshot.read(from: url)
                            if previous.name == name, previous.status(at: snapshot.updatedAt) == snapshot.status,
                               previous.waitingCount == snapshot.waitingCount, previous.activityExpiresAt == snapshot.activityExpiresAt { return }
                        } catch {
                            Logger(subsystem: "NativeAgent", category: "Widget").error(
                                "Replacing unreadable status projection: \(error.localizedDescription, privacy: .public)")
                        }
                    }
                    try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(snapshot), to: url)
                    reload()
                } catch {
                    Logger(subsystem: "NativeAgent", category: "Widget").error("Status publication failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private static func status(_ board: DeskBoardRead, name: String) -> NativeAgentWidgetSnapshot {
        let now = Date()
        let waiting = board.waiting.face.count
        let status: String
        var activityExpiresAt: Date?
        if let waiting, waiting > 0 {
            status = "Waiting on you"
        } else if waiting != nil, board.deskState != nil, case .rows(let jobs) = board.agentJobs {
            lazy var evidence = DeskMovementPresentation.evidence(jobs, on: board.deskState)
            lazy var activities = board.items.map { ($0, DeskMovementPresentation.activity($0, evidence: evidence[$0.handle], now: now)) }
            let work = jobs.lazy.filter({
                DeskActivityState.execution(DeskMovementPresentation.evidence(of: $0), now: now) == .working
            }).max(by: { $0.updatedAt < $1.updatedAt })
            if let work {
                status = "Working on \(MobileDeskProjectionBounds.clipped(NativeAppSecretRedactor.redactText(work.name), to: 240))"
                activityExpiresAt = work.updatedAt.addingTimeInterval(DeskActivityState.movementWindow)
            } else if activities.contains(where: { $0.1 == .stale }) {
                status = "Stale work — activity unconfirmed"
            } else if activities.contains(where: { !$0.0.status.isTerminal && $0.1 == .unknown }) {
                status = "Activity unknown"
            } else if activities.contains(where: { $0.1 == .queued }) {
                status = "Work queued"
            } else if activities.contains(where: { $0.1 == .returned }) {
                status = "Work returned"
            } else if activities.contains(where: { $0.1 == .watching }) {
                status = "Watching"
            } else if activities.contains(where: { $0.1 == .deferred }) {
                status = "Work deferred"
            } else if activities.contains(where: { $0.1 == .blocked }) {
                status = "Work blocked"
            } else {
                status = "Activity unknown"
            }
        } else {
            status = "Status unavailable"
        }
        return NativeAgentWidgetSnapshot(name: name, status: status, waitingCount: waiting, updatedAt: now, activityExpiresAt: activityExpiresAt)
    }
}
