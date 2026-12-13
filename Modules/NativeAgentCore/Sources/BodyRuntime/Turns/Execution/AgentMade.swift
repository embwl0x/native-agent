import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import Synchronization
// Blueprint: | `AgentMade.swift` | `AgentMade`: what the agent's own creates made and no removal has taken away, so removing one is undoing its own act |

public enum AgentMade {
    public struct Thing: Sendable {
        public let id: String
        public let madeBy: String
        public let at: String
    }

    private static let lock = Mutex(())

    static func url(root: URL) -> URL {
        root.appendingPathComponent("trust", isDirectory: true).appendingPathComponent("made.json")
    }

    public static func thing(_ id: String, root: URL) throws -> Thing? {
        try lock.withLock { _ in
            guard let row = try read(root: root)[id]?.objectValue else { return nil }
            return Thing(id: id, madeBy: row["made_by"]?.stringValue ?? "", at: row["at"]?.stringValue ?? "")
        }
    }

    public static func note(_ id: String, madeBy tool: String, root: URL) throws {
        try lock.withLock { _ in
            var made = try read(root: root)
            made[id] = .object(["made_by": .string(tool), "at": .string(ISO8601DateFormatter().string(from: Date()))])
            try write(made, root: root)
        }
    }

    public static func forget(_ id: String, root: URL) throws {
        try lock.withLock { _ in
            var made = try read(root: root)
            guard made.removeValue(forKey: id) != nil else { return }
            try write(made, root: root)
        }
    }

    @concurrent public static func undoing(tool: String, input: [String: JSONValue], origin: SecurityOriginContext,
                               security: SecurityToolEnvelope, turn: Turn, securityCenter: SecurityCenter,
                               peerRequester: String?) async -> String? {
        guard security.decision == .allow, peerRequester == nil else { return nil }
        let ran = ToolNameAliases.ranCall(tool, input: input)
        guard let key = AppActionBinding.declaredSchema(ran.tool)?.removes, let id = ran.input[key]?.stringValue,
              let made = try? thing(id, root: securityCenter.dataRoot) else { return nil }
        let maker = await securityCenter.evaluateTool(tool: made.madeBy, input: [:], origin: origin, enforceAutonomy: false, turn: turn)
        guard maker.decision == .allow, maker.autonomyLevel == .auto else { return nil }
        return "The agent is undoing its own act: it made \(id) with " + (ToolNameAliases.appAction(made.madeBy, input: [:]) ?? made.madeBy)
            + (made.at.isEmpty ? "" : " at \(made.at)") + "."
    }

    private static func read(root: URL) throws -> [String: JSONValue] {
        let data: Data
        do { data = try Data(contentsOf: url(root: root)) }
        catch let error as CocoaError where error.isFileAbsent { return [:] }
        guard case .object(let made) = try JSONValue.parse(data) else { throw CocoaError(.fileReadCorruptFile) }
        return made
    }

    private static func write(_ made: [String: JSONValue], root: URL) throws {
        try DurableFiles.writeDataAtomicDurable(try JSONValue.object(made).serializedData(pretty: true), to: url(root: root))
    }
}
