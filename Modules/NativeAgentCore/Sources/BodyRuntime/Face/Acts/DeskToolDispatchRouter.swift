import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `DeskToolDispatchRouter.swift` | Dispatch a user Desk click through gated admission and report its outcome |

public struct DeskToolDispatchRouter: Sendable {
    public static let surface = "desk"

    public let dataRoot: URL
    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    public func run(tool: String, input: [String: JSONValue]) async throws -> JSONValue {
        let act = ["desk_note", "desk_close"].contains(tool)
            ? PersonAct(by: .tap(door: "mac", device: nil, chat: nil, page: "desk", row: input["handle"]?.stringValue ?? tool),
                        tool: tool, input: input) : nil
        let turn = Turn(dataRoot: dataRoot, session: Happening.stream).with(\.verifiedSessionID, Happening.stream).with(\.personAct, act)
        let reply = try await NativeAgentEngine.forRoot(dataRoot).withPartDoor(
            envelope: .personOnMac("mac_ui:desk:" + tool, surface: Self.surface),
            approvalFiler: DeskClickApprovalFiler(dataRoot: dataRoot), turn: turn) { door in
            try await door.perform(tool, input)
        }
        HandSense.felt(page: Self.surface, tool: tool, input: input, reply: reply, read: false, dataRoot: dataRoot)
        return reply
    }
}

extension DeskToolDispatchRouter {
    public func perform(_ action: DeskQuickAction) async -> DeskActionOutcome {
        do {
            let value = try await run(tool: action.tool, input: action.input)
            return DeskActionResultReader.read(value, fallback: action.pendingLabel)
        } catch {
            return DeskActionOutcome(
                ok: false,
                message: "\(action.pendingLabel) failed: " + UserFacingError.cause(error, action: "run a Desk action"))
        }
    }
}
