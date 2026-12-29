import PersistenceCore
// Blueprint: | `AgentContactEntry.swift` | The agent every contact action answers and takes: who it is, how it stands, what it can do and, in detail, how it is reached |

struct AgentContactEntry: DoorThing {
    static let kind = "agent"
    static let identity = "agent"

    struct ReplyPath: Codable, Sendable {
        let status: String
        let detail: String?
        let since: String?
        let lastGood: String?
        let repairAt: String?
        let repair: String?

        init?(_ row: [String: JSONValue]?) {
            guard let row, let status = row["status"]?.stringValue else { return nil }
            self.status = status
            detail = row["detail"]?.stringValue
            since = row["since"]?.stringValue
            lastGood = row["last_good"]?.stringValue
            repairAt = row["repair_at"]?.stringValue
            repair = row["repair"]?.stringValue
        }
    }

    struct Presence: Codable, Sendable {
        let status: String
        let detail: String?
    }

    struct Proof: Codable, Sendable {
        let route: String
        let at: String
        let endpoint: String?
        let executable: String?
        let version: String?
        let workspace: String?

        init?(_ row: [String: JSONValue]?) {
            guard let row, let route = row["route"]?.stringValue, let at = row["at"]?.stringValue else { return nil }
            (self.route, self.at) = (route, at)
            endpoint = row["endpoint"]?.stringValue
            executable = row["executable"]?.stringValue
            version = row["version"]?.stringValue
            workspace = row["workspace"]?.stringValue
        }
    }

    let agent: String?
    let name: String?
    let state: String?
    let lastAnswered: String?
    let capabilities: [String]?
    let canStartTurn: Bool?
    let supportsNewConversation: Bool?
    let alsoCalled: [String]?
    var trustEnabled: Bool? = nil
    var atTable: Bool? = nil
    var connectionCount: Int? = nil
    var connectionState: String? = nil
    var connectionDetail: String? = nil
    var stateFailure: JSONValue? = nil
    var stateDetail: String? = nil
    var kind: String? = nil
    var description: String? = nil
    var setup: String? = nil
    var remedy: JSONValue? = nil
    var nextCall: JSONValue? = nil
    var personStep: String? = nil
    var setupOwed: Bool? = nil
    var paused: Bool? = nil
    var canAnswerBack: Bool? = nil
    var readInputs: [String]? = nil
    var lastExchange: String? = nil
    var replyState: String? = nil
    var retainedExchanges: Int? = nil
    var lastMessageOut: String? = nil
    var lastTableActivity: String? = nil
    var unavailableNowCheckedAt: String? = nil
    var presence: Presence? = nil
    var replyPath: ReplyPath? = nil
    var readiness: String? = nil
    var conversationID: String? = nil
    var conversationLabel: String? = nil
    var transport: String? = nil
    var route: String? = nil
    var outboundRoute: String? = nil
    var host: String? = nil
    var endpoint: String? = nil
    var ability: String? = nil
    var appBundleID: String? = nil
    var execution: String? = nil
    var executable: String? = nil
    var versionNote: String? = nil
    var referenceVersion: String? = nil
    var workingDirectory: String? = nil
    var workspace: String? = nil
    var credentialConfigured: Bool? = nil
    var roundTripProof: Proof? = nil
    var mcpReturnProof: Proof? = nil
    var foundBy: [String]? = nil
    var settingsFile: String? = nil
    var cardURL: String? = nil
    var recipeDraft: JSONValue? = nil
    var untrustedRemoteData: Bool? = nil
    var handles: [String]? = nil
    var doors: [JSONValue]? = nil

    enum View { case summary, roster, connection }

    init(_ row: [String: JSONValue], view: View = .connection) throws {
        func text(_ key: String) -> String? { row[key]?.stringValue }
        func yes(_ key: String) -> Bool? { row[key]?.boolValue }
        func texts(_ key: String) -> [String]? {
            guard let all = row[key]?.arrayValue?.compactMap(\.stringValue), !all.isEmpty else { return nil }
            return all
        }
        agent = text("agent")
        name = text("name")
        state = text("state")
        lastAnswered = text("last_answered")
        capabilities = texts("capabilities")
        canStartTurn = yes("can_start_turn")
        supportsNewConversation = yes("supports_new_conversation")
        alsoCalled = texts("also_called")
        stateFailure = row["state_failure"]
        guard view != .summary else { return }
        trustEnabled = yes("trust_enabled")
        atTable = yes("at_table")
        handles = texts("handles")
        transport = text("transport")
        canAnswerBack = yes("can_answer_back")
        lastTableActivity = text("last_table_activity")
        lastMessageOut = text("last_message_out")
        if let here = row["presence"]?.objectValue, let status = here["status"]?.stringValue {
            presence = Presence(status: status, detail: here["detail"]?.stringValue)
        }
        replyPath = ReplyPath(row["reply_path"]?.objectValue)
        remedy = row["remedy"]
        nextCall = row["next_call"]
        personStep = text("person_step")
        setupOwed = yes("setup_owed")
        connectionCount = row["connection_count"]?.exactIntegerValue
        if connectionCount != nil {
            if state == "history_unavailable" || state == "unavailable" || lastAnswered == nil { stateDetail = text("state_detail") }
            return
        }
        stateDetail = text("state_detail")
        if text("connection_state") != state { connectionState = text("connection_state") }
        if text("connection_detail") != stateDetail { connectionDetail = text("connection_detail") }
        kind = text("kind")
        description = text("description")
        setup = text("setup")
        paused = yes("paused")
        readInputs = texts("read_inputs")
        lastExchange = text("last_exchange")
        replyState = text("reply_state")
        retainedExchanges = row["retained_exchanges"]?.exactIntegerValue
        unavailableNowCheckedAt = text("unavailable_now_checked_at")
        readiness = text("readiness")
        conversationID = text("conversation_id")
        conversationLabel = text("conversation_label")
        route = text("route")
        outboundRoute = text("outbound_route")
        host = text("host")
        endpoint = text("endpoint")
        ability = text("ability")
        appBundleID = text("app_bundle_id")
        execution = text("execution")
        executable = text("executable")
        versionNote = text("version_note")
        referenceVersion = text("reference_version")
        workingDirectory = text("working_directory")
        workspace = text("workspace")
        credentialConfigured = yes("credential_configured")
        roundTripProof = Proof(row["round_trip_proof"]?.objectValue)
        mcpReturnProof = Proof(row["mcp_return_proof"]?.objectValue)
        foundBy = texts("found_by")
        settingsFile = text("settings_file")
        cardURL = text("card_url")
        recipeDraft = row["recipe_draft"]
        untrustedRemoteData = yes("untrusted_remote_data")
        doors = try row["doors"]?.arrayValue?.compactMap(\.objectValue).map { .object(try AgentContactEntry($0).fields()) }
    }
}

struct AgentContactList: DoorAnswer {
    let contacts: [AgentContactEntry]
    let detail: String
    var note: String? = nil
    var discovery: String? = nil
}

struct AgentConnected: DoorAnswer {
    let detail: String
    let contact: AgentContactEntry
    var changed: Bool? = nil
    var state: String? = nil
    var stateDetail: String? = nil
    var stateFailure: JSONValue? = nil
    var restartRequired: Bool? = nil
    var reopened: String? = nil
    var replacedEntry: String? = nil
    var configPath: String? = nil
    var backupPath: String? = nil
    var entry: String? = nil
    var envFile: String? = nil
    var messageCommand: String? = nil
    var replyCommand: String? = nil
    var outboundRoute: String? = nil
    var probe: JSONValue? = nil
    var discovery: JSONValue? = nil
    var reason: String? = nil
    var sent: Bool? = nil
    var completed: Bool? = nil
    var connected: Bool? = nil
    var connectionCheck: Bool? = nil
    var connectionReplyReceived: Bool? = nil
    var messageSent: Bool? = nil
    var personStep: String? = nil
    var requested: String? = nil
    var remedy: JSONValue? = nil
    var nextCall: JSONValue? = nil
}

struct AgentRenamed: DoorAnswer {
    let agent: String
    let name: String
    let alsoCalled: [String]?
}

struct AgentDeclined: DoorAnswer {
    let name: String
    let detail: String
    let changed: Bool
}

struct AgentChecked: DoorAnswer {
    let detail: String
    var connected: Bool? = nil
    var connectionCheck: Bool? = nil
    var connectionReplyReceived: Bool? = nil
    var messageSent: Bool? = nil
    var probes: JSONValue? = nil
    var checked: [String]? = nil
    var agent: String? = nil
    var host: String? = nil
    var transport: String? = nil
    var recipeVersion: Int? = nil
    var programVersion: String? = nil
    var protocolVersion: JSONValue? = nil
    var executable: String? = nil
    var healed: JSONValue? = nil
    var changed: Bool? = nil
    var dryRun: Bool? = nil
    var sent: Bool? = nil
    var reason: String? = nil
    var remedy: JSONValue? = nil
    var candidates: [String]? = nil
}
