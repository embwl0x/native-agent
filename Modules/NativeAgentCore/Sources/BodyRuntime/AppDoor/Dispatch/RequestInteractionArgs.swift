import Foundation
import PersistenceCore
import ProviderRouting
import NativeAgentShared
import MacNerves
// Blueprint: | `RequestInteractionArgs.swift` | Declared arguments for `RequestInteractionArgs` |

struct RequestInteractionArgs: DoorArgs {
    struct SignIn: DoorObjectSchema {
        static let authorizeField = DoorFieldDescriptor.string("authorize", "https authorize URL; may carry extra query parameters.")
        static let deviceField = DoorFieldDescriptor.string("device", """
            https device authorization URL, given instead of authorize for a device sign-in: the card shows the user the \
            code and opens where they enter it.
            """)
        static let tokenField = DoorFieldDescriptor.string("token", "https token URL.", required: true)
        static let clientIDField = DoorFieldDescriptor.string("client_id", required: true)
        static let scopesField = DoorFieldDescriptor.string("scopes", "One string, space-separated; a service's scope list is joined with spaces.")
        static let redirectField = DoorFieldDescriptor.string("redirect", "A registered http://127.0.0.1:<port>/<path>; default any port, /callback.")
        static let authField = DoorFieldDescriptor.choice("client_auth", ["body", "basic"], """
            How the client authenticates at the token endpoint: in the body (default) or by HTTP Basic.
            """)
        static let resourceField = DoorFieldDescriptor.string("resource", """
            The https address of the protected resource the token is for (RFC 8707), sent with the authorize, token and renewal \
            requests. An MCP server's sign-in takes the server's own address here.
            """)
        static let doorFields = NonEmptyFields(authorizeField, deviceField, tokenField, clientIDField, scopesField, redirectField, authField,
                                               resourceField)
        static let constraints: [String: JSONValue] = ["description": .string("""
            For secret:<name> from a service's OAuth sign-in: NativeAgent runs it (code flow with PKCE, loopback redirect; or a \
            device sign-in) and keeps and renews the token. A client secret the service issued is typed by the user on the \
            card, never sent here.
            """)]
        let authorize: String?
        let device: String?
        let token: String
        let clientID: String
        let scopes: String?
        let redirect: String?
        let clientAuth: String?
        let resource: String?
        let additional: [String: JSONValue]

        init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
            authorize = try door.string(Self.authorizeField)
            device = try door.string(Self.deviceField)
            token = try door.requiredString(Self.tokenField)
            clientID = try door.requiredString(Self.clientIDField)
            scopes = try door.string(Self.scopesField)
            redirect = try door.string(Self.redirectField)
            clientAuth = try door.string(Self.authField)
            resource = try door.string(Self.resourceField)
            additional = door.takeAdditionalFields()
        }
    }

    struct Option: DoorObjectSchema {
        static let idField = DoorFieldDescriptor.string("id", required: true)
        static let labelField = DoorFieldDescriptor.string("label", required: true)
        static let detailField = DoorFieldDescriptor.string("detail")
        static let doorFields = NonEmptyFields(idField, labelField, detailField)
        static let constraints: [String: JSONValue] = [:]
        let option: InlineInteraction.Option

        init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
            let id = try door.requiredString(Self.idField)
            let label = try door.requiredString(Self.labelField)
            let detail = try door.string(Self.detailField)
            let extra = door.takeAdditionalFields()
            option = .init(id: id, label: label, detail: detail ?? extra["description"]?.stringValue)
        }
    }

    static let kindField = DoorFieldDescriptor.choice("kind",
        ["connector", "permission", "model_choice", "api_key", "capability", "choose"],
        "What is needed.", required: true)
    static let targetField = DoorFieldDescriptor.string("target", """
        Canonical id. connector: slack, telegram, mail (Apple Mail), chrome (Chrome extension), iphone (pair iPhone/iPad). \
        permission: calendar, reminders, contacts, mail, messages, notes, music, notify_mac, notify_mobile, spotlight, \
        scheduler (Trust switches); a macOS grant alone: privacy:<grant>, grant one of \(SystemPermissionCapability.requestable); \
        Mac control: shell, file_ops, applescript:<bundle_id> (macOS Automation for one app), jxa, accessibility, system. \
        api_key: openai, anthropic, openrouter, moonshot, meta, google (Gemini), deepseek, amazon_bedrock, or secret:<name> for a keyring secret; sign-in: \
        openai_oauth_direct (ChatGPT), anthropic_oauth_direct (Claude), xai (Grok). capability: image_generation, \
        screen_capture, tts. Image understanding is the settings.image_understanding setting. \
        model_choice: a Providers group id. Omit for choose.
        """)
    static let whyField = DoorFieldDescriptor.string("why", "One sentence: why this is needed, here, now.", required: true)
    static let declineConsequenceField = DoorFieldDescriptor.string("decline_consequence", """
        What happens if they say no. Required for choose; a sensible default is used otherwise.
        """)
    static let alsoNeededField = DoorFieldDescriptor.strings("also_needed", """
        For permission: the other targets this same card asks for, in the forms target takes, so everything still off is one \
        card the user grants once; the card walks them least friction first.
        """)
    static let hostsField = DoorFieldDescriptor.strings("hosts", """
        For secret:<name>: the hosts (api.example.com) a request may carry it to. Where it is already kept for stays granted \
        unless only:true.
        """)
    static let programsField = DoorFieldDescriptor.strings("programs", """
        For secret:<name>: the programs (npx, or an executable's path) it may be handed to; the grant binds each to the file \
        that runs now, and a changed one asks again.
        """)
    static let replaceField = DoorFieldDescriptor.bool("replace", """
        For secret:<name>: ask again though it is kept (expired, revoked, or the user wants a new one); the kept value stays \
        until the new one is.
        """)
    static let removeField = DoorFieldDescriptor.bool("remove", "For secret:<name>: ask the user to remove it from the keyring.")
    static let onlyField = DoorFieldDescriptor.bool("only", """
        For secret:<name>: grant only the hosts and programs named, so it stops going anywhere else it is kept for; the card \
        says which stop.
        """)
    static let signInField = DoorFieldDescriptor.object("sign_in", SignIn.self)
    static let modeField = DoorFieldDescriptor.choice("mode",
            ["read", "write", "read_write"],
            """
                For permission: which axis the blocked call actually needed. Say read or write when that is all it was - omitting \
                this asks for both, which is a wider grant than the work required.
                """
        )
    static let titleField = DoorFieldDescriptor.string("title", "For choose: the question.")
    static let scopeNounField = DoorFieldDescriptor.string("scope_noun", """
        For model_choice: the single piece of work this should apply to, e.g. \"this image\". Supplying it scopes the choice to \
        this request and offers the permanent change as the secondary action.
        """)
    static let optionsField = DoorFieldDescriptor.objects("options", Option.self, description: "For choose and model_choice: the answers, each with a stable id and a label.")
    static let doorFields = [
        kindField, targetField, whyField, declineConsequenceField, alsoNeededField, hostsField, programsField,
        replaceField, removeField, onlyField, signInField, modeField, titleField, scopeNounField, optionsField,
    ]
    let kind: String
    let target: String?
    let why: String
    let declineConsequence: String?
    let alsoNeeded: [String]?
    let hosts: [String]?
    let programs: [String]?
    let replace: Bool?
    let remove: Bool?
    let only: Bool?
    let signIn: SignIn?
    let mode: String?
    let title: String?
    let scopeNoun: String?
    let options: [Option]?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.string(Self.kindField)!
        target = try door.string(Self.targetField)
        why = try door.requiredString(Self.whyField)
        declineConsequence = try door.string(Self.declineConsequenceField)
        alsoNeeded = try door.strings(Self.alsoNeededField)
        hosts = try door.strings(Self.hostsField)
        programs = try door.strings(Self.programsField)
        replace = try door.bool(Self.replaceField)
        remove = try door.bool(Self.removeField)
        only = try door.bool(Self.onlyField)
        signIn = try door.object(Self.signInField, as: SignIn.self)
        mode = try door.string(Self.modeField)
        title = try door.string(Self.titleField)
        scopeNoun = try door.string(Self.scopeNounField)
        options = try door.objects(Self.optionsField, as: Option.self)
    }
}
