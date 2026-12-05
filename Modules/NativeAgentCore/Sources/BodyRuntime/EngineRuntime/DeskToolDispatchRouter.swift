import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `DeskToolDispatchRouter.swift` | Dispatch a user Desk click through gated admission and report its outcome |

public struct DeskToolDispatchRouter: Sendable {
    /// Use a distinct dispatch surface so receipts distinguish the user’s click from the agent’s tool call.
    public static let surface = "desk"

    public let dataRoot: URL
    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot
    }

    public func run(tool: String, input: [String: JSONValue]) async throws -> JSONValue {
        let act = tool == "desk_note"
            ? PersonAct(by: .tap(door: "mac", device: nil, chat: nil, page: "desk", row: input["handle"]?.stringValue ?? tool),
                        tool: tool, input: input) : nil
        let turn = Turn(dataRoot: dataRoot, session: Happening.stream).with(\.verifiedSessionID, Happening.stream).with(\.personAct, act)
        // Desk clicks share chat’s Trust gates; only this boundary supplies their approval filer.
        return try await NativeAgentEngine.forRoot(dataRoot).withPartDoor(
            envelope: .personOnMac("mac_ui:desk:" + tool, surface: Self.surface),
            approvalFiler: DeskClickApprovalFiler(dataRoot: dataRoot), turn: turn) { door in
            try await door.perform(tool, input)
        }
    }
}

extension DeskToolDispatchRouter {
    /// Return transport failures as `ok == false` outcomes so callers always have something to render.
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
