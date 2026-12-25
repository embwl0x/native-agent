import DeskCore
import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `Faults+Sources.swift` | Each owner of faults as one standing reading: how it is asked, the files it reads and the signals that move it |

extension Fault.Owner {
    var reading: String { "what is wrong in " + rawValue }

    func faults(_ root: URL) async throws -> [Fault] {
        switch self {
        case .abilities: try await Faults.abilities(root)
        case .contacts: try await Faults.contacts(root)
        case .cutOffTurns: try await Faults.cutOffTurns(root)
        case .doctor: await Faults.doctor(root)
        case .endings: try Faults.endings(root)
        case .mind: try await Faults.mind(root)
        case .turns: await Faults.turns(root)
        }
    }

    func files(_ root: URL) -> [URL] {
        func at(_ paths: [String]) -> [URL] { paths.map { root.appendingPathComponent($0) } }
        return switch self {
        case .abilities: at([AbilityStore.runsPath, "clock/times.json"])
        case .contacts: at([Asked.relativePath, AgentConversationStore.relativePath, "agents/discovery.json", "agents/jobs.json",
            "agents/peers.json", "agents/recipes", "life-id"]) + HeldSends(dataRoot: root).workPaths
            + Faults.settingsLeft(root)
        case .cutOffTurns: ((try? Faults.unfinished(root)) ?? []).compactMap {
            try? TurnCheckpoint.path(dataRoot: root, sessionId: $0.session, turnId: $0.turn)
        }
        case .doctor: []
        case .endings: [SystemReport.folders[0]]
        case .mind: at(["memory/profile.json", NativeAgentPublicSafety.completionMarkerPath, NativeAgentPublicSafety.completionIntentPath,
            NativeAgentPublicSafety.resetIntentPath]) + [AbilityStore(dataRoot: root).surpriseWindowURL]
        case .turns: at(["bots/definitions", "bots/missed-runs.json", "bots/run-queue.json", "clock/times.json", "desk/desk_ops.jsonl",
            "telegram/bots", "user_prefs.json", "workflows/approvals/requests.json", "workflows/approvals/telegram-deliveries.json"])
            + ((try? TelegramUpdateInbox.inboxes(dataRoot: root)) ?? []).map(\.indexPath)
        }
    }

    var signals: [Notification.Name] {
        switch self {
        case .abilities: [AbilityStore.DidChange.name, AbilityStore.lastRunDidChange]
        case .contacts: [Fault.Moved.name, ExperienceStore.Moved.name, ChatTranscriptDidChange.name]
        case .cutOffTurns: [ChatCancelFlag.InFlightDidChange.name]
        case .doctor: [Fault.Moved.name, DoctorFacade.reported]
        case .endings: []
        case .mind: [Fault.Moved.name, ExperienceStore.Moved.name]
        case .turns: [Fault.Moved.name, GrantedSenses.FailingDidChange.name]
        }
    }

    func hears(_ notification: Notification) -> Bool {
        switch notification.name {
        case Fault.Moved.name: Fault.Moved.owner(notification) == self
        case ExperienceStore.Moved.name: ExperienceStore.Moved.touches(notification) { $0.kind == (self == .mind ? .thought : .message) }
        case ChatTranscriptDidChange.name: (notification.object as? String)?.hasPrefix("agent-") ?? true
        default: true
        }
    }
}
