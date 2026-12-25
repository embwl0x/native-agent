import PersistenceCore
// Blueprint: | `Introspection.swift` | `Introspection`: the live runtime, provider, build and conversation as `agent.introspect` answers them |

struct Introspection: DoorAnswer {
    struct Provider: Codable, Sendable {
        var name: String?
        var model: String?
        var surface: String?
        var reasoningEffort: String?
        let source: String
        var error: String?
    }

    struct Window: Codable, Sendable {
        let summary: String
        let effectiveTokens: Int
        let nativeWindowTokens: Int
        let requestOutputAllowanceTokens: Int
        let meaning: String
    }

    struct Build: Codable, Sendable {
        let version: String?
        let build: String?
        let exactSourceRevision: String?
        let sourceDirty: Bool?
        let sourceContentId: String?
        let unavailableReason: String?
    }

    struct Launch: Codable, Sendable {
        let runtimeInstanceId: String
        let processId: Int
        let note: String
    }

    struct Diagnostics: Codable, Sendable {
        let activeTools: [String]
        let availableToolCount: Int
        let toolCountNote: String
        let personaRoot: String
        let readRoot: String
        let trustedWorkspaceRoots: [String]
        let outcomeDimensionHealth: JSONValue
    }

    let provider: Provider
    var contextWindow: Window?
    let build: Build
    var conversationSessionId: String?
    let bundleId: String?
    let dataRoot: String
    let launch: Launch
    let toolState: String
    var diagnostics: Diagnostics?
}
