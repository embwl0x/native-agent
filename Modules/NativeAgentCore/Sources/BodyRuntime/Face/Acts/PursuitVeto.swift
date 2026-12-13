import Foundation
import OSLog
import DeskCore
import NativeAgentCore
// Blueprint: | `PursuitVeto.swift` | Settle user vetoes through the Desk store |

public actor PursuitVeto {
    public enum Outcome: Equatable, Sendable {
        case completed
        case alreadyVetoed
        case inFlight
        case failed(String)
        case journalUnavailable(String)
    }

    public static let rationale = "Vetoed on the Desk."
    private static let logger = Logger(subsystem: "com.nativeagent.app", category: "pursuit-veto")

    private let store: DeskStore
    private var inFlightHandles: Set<String> = []

    public init(dataRoot: URL) {
        self.store = DeskStore(dataRoot: dataRoot)
    }

    static func journalFailure(_ detail: String) -> ToolFailureError {
        let words = detail + " Then try the veto again."
        return ToolFailureError(words, effects: .none, owner: "Desk", nextCall: DeskRepairAction.nextCall,
            code: "desk_unavailable", instruction: DeskError.repairInstruction, recovery: .repair)
    }

    public func veto(_ handle: String) async -> Outcome {
        guard inFlightHandles.insert(handle).inserted else { return .inFlight }
        defer { inFlightHandles.remove(handle) }
        do {
            return try await store.vetoPursuit(handle, note: Self.rationale) == nil
                ? .alreadyVetoed
                : .completed
        } catch {
            Self.logger.error("Veto failed: \(String(describing: error), privacy: .public)")
            switch error {
            case DeskError.unknownHandle:
                return .failed("This item could not be found on the Desk.")
            case DeskError.notAPursuit:
                return .failed("This item is not a pursuit.")
            case DeskError.vetoRefusedTerminal:
                return .failed("This pursuit is already closed.")
            case DeskError.terminalStatusRefusedNonTerminalChild:
                return .failed("This pursuit has unfinished child items. Close them before vetoing it.")
            case DeskError.pursuitFieldMissing:
                return .failed("The veto reason is missing.")
            case DeskError.compactionBaseCorrupt, DeskError.compactionBaseUnreadable, DeskError.journalUnavailable:
                return .journalUnavailable(error.localizedDescription)
            default:
                return .failed("The veto could not be saved. Try again.")
            }
        }
    }
}
