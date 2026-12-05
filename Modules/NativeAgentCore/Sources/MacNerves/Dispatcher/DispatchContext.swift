import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DispatchContext.swift` | In-process connector dispatch authority, roots and read options |

public struct DispatchContext: Sendable {
    public var turn: Turn?
    public var deadlines: OperationDeadlines
    public var fileReadOptions: FileReadOptions
    public var repoRoot: URL?
    public var surface: String
    public var persona: String
    public var dataRoot: URL?
    public var workspaceRoot: URL?
    public var extraAllowedRoots: [URL]
    public var extra: [String: JSONValue]

    public init(
        repoRoot: URL?,
        surface: String,
        persona: String,
        extra: [String: JSONValue] = [:],
        dataRoot: URL? = nil,
        workspaceRoot: URL? = nil,
        extraAllowedRoots: [URL] = [],
        turn: Turn?, deadlines: OperationDeadlines, fileReadOptions: FileReadOptions = .init()
    ) {
        self.turn = turn; self.deadlines = deadlines; self.fileReadOptions = fileReadOptions
        self.repoRoot = repoRoot
        self.surface = surface
        self.persona = persona
        self.extra = extra
        self.dataRoot = dataRoot
        self.workspaceRoot = workspaceRoot
        self.extraAllowedRoots = extraAllowedRoots
    }

    public static func defaultForSurface(_ surface: String, turn: Turn?, deadlines: OperationDeadlines) -> DispatchContext {
        DispatchContext(repoRoot: nil, surface: surface, persona: "", turn: turn, deadlines: deadlines)
    }

}
