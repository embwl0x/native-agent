import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ConnectorActionContext.swift` | Resolved connector dispatch roots and sensitive data scope |

let connectorSensitiveDataSubpaths = Set(MacControlSensitivePathFence.bannedDataRootSegments.map { $0.joined(separator: "/") }
    + MacControlSensitivePathFence.bannedDataRootFiles)
let connectorPartPrivateDataSubpaths = [
    "credentials", "connectors", "telegram/config.json", "slack/config.json",
    "mobile", "mobile_push", "notifications/push_tokens.json",
    "claude", "bridge-config",
]
public struct ConnectorActionContext: Sendable {
    public var turn: Turn?
    let surface: String
    public var readOptions: FileReadOptions
    public var repoRoot: URL?
    public var fileAccess: [String: JSONValue]
    public var dataRoot: URL?
    public var extraAllowedRoots: [URL]
    public var personaRoot: URL?
    public var workspaceRoot: URL?
    var appDataWrite: Bool? {
        guard let reach = turn?.fileReach, let dataRoot,
              reach.root.standardizedFileURL.resolvingSymlinksInPath().path == dataRoot.standardizedFileURL.resolvingSymlinksInPath().path else { return nil }
        return reach.write
    }
    public init(
        repoRoot: URL?,
        fileAccess: [String: JSONValue] = [:],
        dataRoot: URL? = nil,
        extraAllowedRoots: [URL] = [],
        personaRoot: URL? = nil,
        workspaceRoot: URL? = nil,
        turn: Turn?, surface: String = "",
        readOptions: FileReadOptions = .init()
    ) {
        let dataRoot = dataRoot.flatMap { $0.path.isEmpty ? nil : $0 }
        self.repoRoot = repoRoot.flatMap { $0.path.isEmpty ? nil : $0 }
        self.fileAccess = fileAccess
        self.dataRoot = dataRoot
        self.extraAllowedRoots = extraAllowedRoots
        self.personaRoot = personaRoot.flatMap { $0.path.isEmpty ? nil : $0 }
        self.workspaceRoot = workspaceRoot.flatMap { $0.path.isEmpty ? nil : $0 }
        self.surface = surface
        self.turn = turn; self.readOptions = readOptions
    }
    public static func fromDispatch(_ ctx: DispatchContext) -> ConnectorActionContext {
        var fa: [String: JSONValue] = [:]
        if case .object(let obj)? = ctx.extra["file_access"] { fa = obj }
        return ConnectorActionContext(
            repoRoot: ctx.repoRoot,
            fileAccess: fa,
            dataRoot: ctx.dataRoot,
            extraAllowedRoots: ctx.extraAllowedRoots,
            workspaceRoot: ctx.workspaceRoot,
            turn: ctx.turn, surface: ctx.surface, readOptions: ctx.fileReadOptions
        )
    }
}
public func connectorPathIsSensitiveData(_ path: URL, dataRoot: URL, turn: Turn?) -> Bool {
    FileSystemActions.isSensitiveDataPath(
        path,
        ConnectorActionContext(repoRoot: nil, dataRoot: dataRoot, turn: turn)
    )
}
