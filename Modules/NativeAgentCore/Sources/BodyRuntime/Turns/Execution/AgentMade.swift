import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `AgentMade.swift` | `AgentMade`: what the agent's own creates made and no removal has taken away, so removing one is undoing its own act |

public enum AgentMade {
    public struct Thing: Sendable {
        public let id: String
        public let madeBy: String
        public let at: String
    }

    private static func made(_ root: URL) -> Kept<[String: JSONValue]> {
        .at(root.appendingPathComponent("trust/made.json"), empty: [:], form: .object(pretty: true))
    }

    public static func thing(_ id: String, root: URL) throws -> Thing? {
        guard let row = try made(root).read()[id]?.objectValue else { return nil }
        return Thing(id: id, madeBy: row["made_by"]?.stringValue ?? "", at: row["at"]?.stringValue ?? "")
    }

    public static func note(_ id: String, madeBy tool: String, root: URL) throws {
        try made(root).edit { $0[id] = .object(["made_by": .string(tool), "at": .string(NativeTimestampFormat.plainZulu(Date()))]) }
    }

    public static func forget(_ id: String, root: URL) throws {
        try made(root).edit { $0[id] = nil }
    }

    @concurrent public static func undoing(tool: String, input: [String: JSONValue], origin: SecurityOriginContext,
                               security: SecurityToolEnvelope, turn: Turn, securityCenter: SecurityCenter,
                               peerRequester: String?) async -> String? {
        guard security.decision == .allow, peerRequester == nil else { return nil }
        let ran = ToolNameAliases.ranCall(tool, input: input)
        guard let key = AppActionBinding.declaredSchema(ran.tool)?.removes, let id = ThingArgument.id(ran.input[key]),
              let made = try? thing(id, root: securityCenter.dataRoot) else { return nil }
        let maker = await securityCenter.evaluateTool(tool: made.madeBy, input: [:], origin: origin, enforceAutonomy: false, turn: turn)
        guard maker.decision == .allow, maker.autonomyLevel == .auto else { return nil }
        return "The agent is undoing its own act: it made \(id) with " + (ToolNameAliases.appAction(made.madeBy, input: [:]) ?? made.madeBy)
            + (made.at.isEmpty ? "" : " at \(made.at)") + "."
    }

}
