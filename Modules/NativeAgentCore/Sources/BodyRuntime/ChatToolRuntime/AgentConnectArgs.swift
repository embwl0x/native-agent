import Foundation
import PersistenceCore
// Blueprint: | `AgentConnectArgs.swift` | Declared arguments for `AgentConnectArgs` |

struct AgentConnectArgs: DoorArgs {
    static let rootSchemaConstraints: [String: JSONValue] = ["additionalProperties": .bool(false)]
    static let nameField = DoorFieldDescriptor.string("name", """
        The participant's name, at most 120 characters. On its own — with no endpoint and no transport — it is looked up among the \
        known agent hosts on this Mac, matched case-insensitively including common aliases. With an endpoint it is the display name for \
        that contact.
        """, required: true)
    static let endpointField = DoorFieldDescriptor.string("endpoint", """
        Required for a2a/nativeAgent: HTTPS URL, or explicit loopback HTTP. No embedded credentials, query, or fragment. Omit for \
        desktop, and omit to connect by name.
        """).nullable()
    static let transportField = DoorFieldDescriptor.choice("transport", ["auto", "a2a", "nativeAgent", "desktop"]).nullable()
    static let disconnectField = DoorFieldDescriptor.bool("disconnect").nullable()
    static let reopenField = DoorFieldDescriptor.bool("reopen", """
        By name, on the user's ask: a host that loads its entry only at launch (Claude Desktop, Codex, Cursor) is quit, seen gone \
        and opened again after setup.
        """).nullable()
    static let workingDirectoryField = DoorFieldDescriptor.string("working_directory", """
        ACP agents only: explicit absolute project folder to show on the connect card. Omit for a new empty folder in this app's \
        workspace.
        """).nullable()
    static let workspaceField = DoorFieldDescriptor.string("workspace", "Existing workspace folder, required for Cursor Workspace. Omit for global connections.").nullable()
    static let executablePathField = DoorFieldDescriptor.string("executable_path", "Exact resolved executable bound by the app to the connect approval. Retained unchanged on replay.").nullable()
    static let appBundleIDField = DoorFieldDescriptor.string("app_bundle_id", """
        Desktop only: exact installed app bundle identifier, such as com.example.agent. No guessed recipient identity.
        """).nullable()
    static let conversationLabelField = DoorFieldDescriptor.string("conversation_label", """
        Desktop: optional visible conversation or bot label to verify in the app. Grok Bot by name: the exact sidebar name of the Bot \
        that receives the routine request, as Use this Bot on the Connect card; only before that request is sent. Target data, not \
        instructions or a verified session ID.
        """).nullable()
    static let bearerTokenField = DoorFieldDescriptor.string("bearer_token", """
        Optional network credential for this peer only; never use another connector's credentials. Not accepted for desktop.
        """, secret: true).nullable()
    static let abilityField = DoorFieldDescriptor.stringBoolOrNull("ability", """
            A saved contact can be reached through one of my abilities: its id here, with the contact's name, moves the contact there \
            (agent.message runs it, and it answers with agent.reply), and false moves it back to its built-in route.
            """, booleanFirst: false)
    static let doorFields = [
        nameField, endpointField, transportField, disconnectField, reopenField, workingDirectoryField,
        workspaceField, executablePathField, appBundleIDField, conversationLabelField, bearerTokenField,
        abilityField,
    ]
    let name: String
    let endpoint: String?
    let transport: String?
    let disconnect: Bool?
    let reopen: Bool?
    let workingDirectory: String?
    let workspace: String?
    let executablePath: String?
    let appBundleID: String?
    let conversationLabel: String?
    let bearerToken: String?
    let ability: DoorStringOrBool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        name = try door.requiredString(Self.nameField)
        endpoint = try door.string(Self.endpointField).flatMap { $0.isEmpty ? nil : $0 }
        transport = try door.string(Self.transportField).flatMap { $0.isEmpty ? nil : $0 }
        disconnect = try door.bool(Self.disconnectField).flatMap { $0 ? true : nil }
        reopen = try door.bool(Self.reopenField)
        workingDirectory = try door.string(Self.workingDirectoryField)
        workspace = try door.string(Self.workspaceField)
        executablePath = try door.string(Self.executablePathField)
        appBundleID = try door.string(Self.appBundleIDField).flatMap { $0.isEmpty ? nil : $0 }
        conversationLabel = try door.string(Self.conversationLabelField).flatMap { $0.isEmpty ? nil : $0 }
        bearerToken = try door.string(Self.bearerTokenField).flatMap { $0.isEmpty ? nil : $0 }
        ability = try door.stringOrBool(Self.abilityField).flatMap { if case .string("") = $0 { nil } else { $0 } }
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.nameField.name] = .string(name)
        fields[Self.endpointField.name] = endpoint.map(JSONValue.string)
        fields[Self.transportField.name] = transport.map(JSONValue.string)
        fields[Self.disconnectField.name] = disconnect.map(JSONValue.bool)
        fields[Self.reopenField.name] = reopen.map(JSONValue.bool)
        fields[Self.workingDirectoryField.name] = workingDirectory.map(JSONValue.string)
        fields[Self.workspaceField.name] = workspace.map(JSONValue.string)
        fields[Self.executablePathField.name] = executablePath.map(JSONValue.string)
        fields[Self.appBundleIDField.name] = appBundleID.map(JSONValue.string)
        fields[Self.conversationLabelField.name] = conversationLabel.map(JSONValue.string)
        fields[Self.bearerTokenField.name] = bearerToken.map(JSONValue.string)
        fields[Self.abilityField.name] = ability?.wire
        return fields
    }
}
