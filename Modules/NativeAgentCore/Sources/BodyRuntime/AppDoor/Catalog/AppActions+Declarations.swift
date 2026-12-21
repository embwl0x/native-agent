import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+Declarations.swift` | Seed actions, owner schemas, fixed input and hot-action vocabulary |

extension AppActions {
    static let abilitySaveSchema = LLMToolSchema(name: "ability_manage", toolClass: .write,
        description: """
            Save a new ability or revise one. Only id is always required; a new ability also needs description and code. Revisions inherit omitted fields. \
            Code is function run(input) or async function run(input), returning plain JSON; call the app as app.<page>.<action>(args) or app({action, args}) \
            / app({actions:[…]}) (app and host calls answer at once and may be awaited).
            """,
        parametersJSON: try! Parts.saveArgumentsSchema.serializedData(pretty: false))

    static func arguments(_ tool: String, _ properties: [String: JSONValue], required: [String] = [], read: Bool = false) -> LLMToolSchema {
        LLMToolSchema(name: tool, toolClass: read ? .read : .write, description: "",
            parametersJSON: try! JSONValue.object(["type": .string("object"), "properties": .object(properties),
                "required": .array(required.map(JSONValue.string))]).serializedData(pretty: false))
    }

    static let queueReport = ToolSchema.enumStringSchema(["quiet", "reply"])
    static let queueAddSchema = arguments("my_queue", ["text": ToolSchema.strSchema(),
        "when": SchedulerJobNormalizer.intentionWhenSchema, "until": .object([:]), "report": queueReport,
        "say": ToolSchema.strSchema(), "action": .object([:]),
        "pursuit": .object(["type": .string("object"), "additionalProperties": .bool(false),
            "properties": .object(["title": ToolSchema.strSchema(), "why": ToolSchema.strSchema(), "done": ToolSchema.strSchema(),
                                   "abandon": ToolSchema.strSchema()]),
            "required": .array(["title", "why", "done", "abandon"].map(JSONValue.string))])], required: ["text"])
    static let causeSchema: JSONValue = {
        func exact(_ fields: [String: JSONValue]) -> JSONValue {
            .object(["type": .string("object"), "properties": .object(fields),
                     "required": .array(fields.keys.sorted().map(JSONValue.string)), "additionalProperties": .bool(false)])
        }
        return .object(["oneOf": .array([
            exact(["at": ToolSchema.strSchema()]), exact(["desk": ToolSchema.strSchema()]),
            exact(["happening": exact(["kind": ToolSchema.enumStringSchema(Happening.Kind.allCases.map(\.rawValue)),
                                      "subject": ToolSchema.strSchema()])]),
        ])])
    }()
    static let queueWaitSchema = ToolSchema.nullable(causeSchema)
    static let queueUpdateSchema = arguments("my_queue", ["id": ToolSchema.strSchema(),
        "text": ToolSchema.strSchema("The step's new words, whole; they replace the old ones."),
        "action": .object([:]), "say": .object([:]), "when": SchedulerJobNormalizer.intentionWhenSchema,
        "until": .object([:]), "report": queueReport, "wait_for": queueWaitSchema], required: ["id"])

    static let agentJobSchema = arguments("agent_job", [
        "codex_thread": ToolSchema.strSchema("""
            Codex only. Continue this exact existing UUID from codex.sessions with a new job. Omit for a fresh chat. Without where, use \
            the thread's checked folder read-only. For a session another client owns, use codex.queue separately. Never resend an uncertain turn.
            """),
        "agent": ToolSchema.strSchema("""
            Who takes the job: a contact's name or peer:<id> from agent.contacts, or self for a line of my own: a turn of mine in its own work \
            conversation, with my hand, Trust and present.
            """),
        "instructions": ToolSchema.strSchema("""
            For agent self only: who this line is (a researcher, a critic, a specialist), in your words; they stand in place of my persona. Omit and \
            the line is the agent.
            """),
        "as": ToolSchema.strSchema("""
            For agent self only: a saved helper's name or id from bot.list; the line is that helper doing this job, with its words and its pinned model, \
            in a fresh conversation of its own with my whole mind and hands; not with instructions.
            """),
        "provider": ToolSchema.strSchema("""
            For agent self only, with model and effort: the connected account the line thinks on; needed only when more than one offers that model.
            """),
        "model": ToolSchema.strSchema("For agent self only, with effort: the model the line thinks with; bot.list include_models true lists them."),
        "effort": ToolSchema.strSchema("For agent self only, with model: the line's Think level for that model."),
        "from": ToolSchema.enumStringSchema(["here"], """
            For agent self only: here, and the line is born knowing this conversation as it stood at this call, read from it in place, then its own; \
            not in a turn another agent's words reach.
            """),
        "result": .object(["type": .string("object"), "description": .string("""
            For agent self only: a JSON schema of type object or array for the line's answer; the line ends its answer with one such value, and \
            agent.read returns it as value, or value_error naming the first problem.
            """)]),
        "brief": ToolSchema.strSchema("The job in your words: what to make or change, and what done looks like."),
        "continue": ToolSchema.strSchema("""
            With the same worker, name the prior job id when sending back a shortfall on its commission. For self: the id of an ended line of your own that this conversation started; brief becomes its next turn in its own \
            conversation under the same id, and it keeps what it was born with, so no instructions, as, provider, model, effort, from, result, done \
            or desk. A working line is waited for with await_with first.
            """),
        "where": ToolSchema.strSchema("""
            Another agent only: the one folder it works in, or a git repository's folder; omit for work that needs no place. It cannot overlap my \
            data or credential roots, including their parents. A Git checkout is allowed; Git metadata directories are refused, including for linked \
            worktrees. An omitted where's saved starting folder still passes the credential fence. A self line has my hands.
            """),
        "reach": .object(["type": .string("object"), "additionalProperties": .bool(false), "description": .string("""
            Another agent only: what it may touch within Trust and this turn's file access: writes default true with where, false under read_only; \
            explicit writes under read_only and jobs under none are refused. Network (default false) needs Full Mac. A self line has my Trust.
            """), "properties": .object(["writes": ToolSchema.boolSchema(), "network": ToolSchema.boolSchema()])]),
        "done": .object(["type": .string("object"), "additionalProperties": .bool(false), "description": .string("""
            The check of the result, one of {command} (another agent only: a shell command run in where under reach; exit 0 passes), {file} (a file there \
            modified during the job; one already there and not modified since it began leaves it delivered, unchecked) or {grep, in} (the regex matches in that file). Without it the job ends delivered, unchecked, never done.
            """), "properties": .object(["command": ToolSchema.strSchema(), "file": ToolSchema.strSchema(), "grep": ToolSchema.strSchema(),
                "in": ToolSchema.strSchema()])]),
        "desk": ToolSchema.strSchema("The Desk item this job carries, as desk.read names it."),
    ], required: ["agent", "brief"])

    static func composer(_ verb: String) -> [String: JSONValue] {
        ["target": .string("composer"), "verb": .string(verb)]
    }
    static func pane(_ verb: String) -> [String: JSONValue] {
        ["target": .string("pane"), "verb": .string(verb)]
    }
    static func verb(_ verb: String) -> [String: JSONValue] { ["verb": .string(verb)] }
    static func press(_ button: String) -> [String: JSONValue] {
        ["verb": .string("act"), "action": .string(button)]
    }
    static func card(_ action: String) -> [String: JSONValue] { ["action": .string(action)] }

    package static var seedActions: [AppAction] { get throws { try seedInventory.get() } }
    private static let seedInventory: Result<[AppAction], Error> = Result {
        var actions = homeGroup()
        actions += chatGroup()
        actions += studioGroup()
        actions += settingsGroup()
        actions += mindGroup()
        actions += try abilityGroup()
        actions += try queueGroup()
        actions += try traceGroup()
        actions += try deskGroup()
        actions += try memoryGroup()
        actions += try botGroup()
        actions += try personalityGroup()
        actions += try agentGroup()
        actions += try personalAppsGroup()
        actions += try filesGroup()
        actions += try browserGroup()
        actions += try chatHistoryGroup()
        actions += try macGroup()
        actions += try agentPageVerbs + trustSettingsInboxVerbs + providersConnectorsCapabilitiesVerbs
        return actions
    }

    static var actArgs: [DoorActionArguments.Field]? { get throws { try foldSchemas["act"].map {
        try ToolSignature.doorArgs($0.parametersJSON).map {
            DoorActionArguments.Field(admitted: ["verb", "target"].contains($0) ? $0 + "?" : $0)
        }
    } } }

    static let layoutScope = SurfaceLayout.vocabulary.map { surface, about, blocks in
        ([surface, about] + blocks.map { $0.name + " " + $0.shows }).joined(separator: " ")
    }.joined(separator: " ") + " " + SurfaceLayout.profilesAbout

    public static let bornKnowing = ["undo", "time.now", "context.expand", "mind.inner_state", "agent.introspect", "ability.list",
                             "ability.read", "trace.recent", "desk.read", "memory.recall", "memory.commit",
                             "bot.reply", "agent.contacts", "agent.message", "agent.read", "agent.connect",
                             "agent.jobs", "mail.recent",
                             "calendar.upcoming", "files.read", "files.list", "files.write", "files.trash", "chat.search",
                             "result.page", "mac.look", "mac.point", "mac.system_info", "mac.volume", "mac.act", "mac.go", "sense.make"]
}
