import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ConnectorActionContext.swift` | Resolved connector dispatch roots and sensitive data scope |

/// Sensitive data subpaths stay fenced even when allowed roots include data_root.
let connectorSensitiveDataSubpaths: Set<String> = [
    "oauth",
    "oauth_tokens",
    "secrets",
    "security",
    "trust",
    "pairings",
    "providers",
    "codex_home",
    "codex_child_home",
    "macctl_bridge.json",
    "browser_ipc.json",
    "trust_policy.json",
    "senses/ledger",
    "senses/news",
]
let connectorPartPrivateDataSubpaths = [
    "credentials", "connectors", "telegram/config.json", "slack/config.json",
    "mobile", "mobile_push", "notifications/push_tokens.json",
    "claude", "bridge-config",
]
public struct ConnectorActionContext: Sendable {
    public var turn: Turn?
    public var readOptions: FileReadOptions
    public var didOpenAppendHandle: (@Sendable () -> Void)?
    public var repoRoot: URL?
    public var fileAccess: [String: JSONValue]
    public var dataRoot: URL?
    public var extraAllowedRoots: [URL]
    /// An absent explicit root resolves through defaultPersonaRoot for this context's data root.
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
        turn: Turn?,
        readOptions: FileReadOptions = .init(),
        didOpenAppendHandle: (@Sendable () -> Void)? = nil
    ) {
        let dataRoot = dataRoot.flatMap { $0.path.isEmpty ? nil : $0 }
        self.repoRoot = repoRoot.flatMap { $0.path.isEmpty ? nil : $0 }
        self.fileAccess = fileAccess
        self.dataRoot = dataRoot
        self.extraAllowedRoots = extraAllowedRoots
        self.personaRoot = personaRoot.flatMap { $0.path.isEmpty ? nil : $0 }
        self.workspaceRoot = workspaceRoot.flatMap { $0.path.isEmpty ? nil : $0 }
        self.turn = turn; self.readOptions = readOptions; self.didOpenAppendHandle = didOpenAppendHandle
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
            turn: ctx.turn, readOptions: ctx.fileReadOptions
        )
    }
}
/// Basic and Full Mac readers share the same sensitive-subtree fence.
public func connectorPathIsSensitiveData(_ path: URL, dataRoot: URL, turn: Turn?) -> Bool {
    FileSystemActions.isSensitiveDataPath(
        path,
        ConnectorActionContext(repoRoot: nil, dataRoot: dataRoot, turn: turn)
    )
}
