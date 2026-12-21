import Synchronization
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import os
import PersistenceCore
// Blueprint: | `AppToolExecutor+ToolSchemas.swift` | `AppToolExecutor`, `appToolSchemas`, `modelSchemas`; the agent's hand, kept across launches in `chat/hand.json` and drawn again when One Door's kept-hand rule does not keep it |

extension AppToolExecutor {
    public static func appToolSchemas(includeDoor: Bool = true) -> [LLMToolSchema] {
        includeDoor ? Hand.door() + nonDoorSchemas : nonDoorSchemas
    }

    public var modelSchemas: [LLMToolSchema] {
        Self.appToolSchemas().filter { Self.buckets[$0.name] != nil }.sorted { $0.name < $1.name }
    }

    private static let nonDoorSchemas = makeAppToolSchemas(includeDoor: false)

    enum Hand {
        struct Drawn: Sendable {
            let from: Set<String>
            let forms: [String: String]
            let door: [LLMToolSchema]
        }
        struct Kept: Codable, Sendable {
            var root: String
            var from: [String]
            var digest: String
            var abilities: [String: String]
            var authored: [String]
            var usedAt: Date
        }
        struct State {
            let reads = LatestRead()
            var drawn: Drawn?
            var kept: Kept?
            var pending: Set<String>?
            var refused = false
            var changedAbilities = Set<String>()
            var knownAuthored = Set<String>()
            var confirmedAppendix: [String] = []
            var current: (done: Set<String>, door: [LLMToolSchema])?
        }
        static let state = Mutex(State())
        static let warmFor: TimeInterval = 3_600
        static let stampEvery: TimeInterval = 60
        static var keptURL: URL { PersistenceCore.defaultDataRoot().appendingPathComponent("chat/hand.json") }
        static let hearing: Bool = {
            let root = AbilityStore(dataRoot: PersistenceCore.defaultDataRoot()).root
            _ = NotificationCenter.default.addObserver(forName: AbilityStore.DidChange.name, object: nil, queue: nil) { event in
                guard let path = event.object as? String else { return }
                let url = URL(fileURLWithPath: path)
                guard url.path == root.path || url.deletingLastPathComponent().path == root.path else { return }
                Hand.state.withLock { state in
                    state.reads.write {
                        if url.path != root.path { state.changedAbilities.insert(url.lastPathComponent) }
                        state.current = nil
                    }
                }
            }
            return true
        }()

        static var pending: Set<String>? { state.withLock { $0.pending } }

        @discardableResult
        static func settle(_ tools: Set<String>, offered: Set<String>) -> Bool {
            state.withLock { state in
                if state.pending == tools {
                    if tools.isSubset(of: offered) {
                        state.pending = nil
                    } else {
                        state.reads.write {
                            state.drawn = nil
                            state.kept = nil
                            state.pending = nil
                            state.refused = true
                            state.changedAbilities = []
                            state.knownAuthored = []
                            state.confirmedAppendix = []
                            state.current = nil
                        }
                    }
                }
                return !state.refused
            }
        }

        static func used(at now: Date = Date()) {
            guard var kept = state.withLock({ state in state.kept.flatMap { now.timeIntervalSince($0.usedAt) >= stampEvery ? $0 : nil } })
            else { return }
            kept.usedAt = now
            do {
                try FileManager.default.createDirectory(at: keptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try DurableFiles.atomicWrite(JSONEncoder().encode(kept), to: keptURL, privateFile: true)
            } catch {
                ModuleLog(category: "AppDoor")("The hand could not be kept: %@", error.localizedDescription, level: .error)
                return
            }
            state.withLock { state in
                if state.kept?.digest == kept.digest, let at = state.kept?.usedAt, at < now { state.kept?.usedAt = now }
            }
        }

        static func rootIdentity() -> String? {
            let root = PersistenceCore.defaultDataRoot()
            return (try? DataRootLife.current(in: root)).map { root.standardizedFileURL.path + "\u{1f}" + $0 }
        }

        static func abilityDigests() throws -> [String: String] {
            let files = try AbilityStore(dataRoot: PersistenceCore.defaultDataRoot()).files(includeProposals: false)
            return try Dictionary(files.map { file in
                (file.id, SHA256Hex.of(utf8: file.bodyDigest + (try JSONValue.object(file.metadata).serialize(pretty: false))))
            }, uniquingKeysWith: { first, _ in first })
        }

        static func door() -> [LLMToolSchema] {
            _ = hearing
            var gaps: [String: JSONValue] = [:]
            let (done, uses, drawn, refused, changedAbilities, cached, ticket) = state.withLock { state in
                let done: Set<String>, uses: [String: Int]
                do {
                    let lane = TurnTracePersistLane()
                    let read = (try lane.doneVerbs(), try lane.doneUses())
                    done = read.0
                    uses = read.1
                } catch {
                    done = []
                    uses = [:]
                    gaps["record"] = .string(error.localizedDescription)
                }
                let cached = state.current.flatMap { $0.done == done && gaps.isEmpty ? $0.door : nil }
                let ticket = cached == nil ? state.reads.begin() : nil
                return (done, uses, state.drawn, state.refused, state.changedAbilities, cached, ticket)
            }
            if let cached { return cached }
            let now = Date()
            let identity = drawn == nil ? rootIdentity() : nil
            var prior: Kept?
            if drawn == nil, !refused, let data = try? Data(contentsOf: keptURL), let read = try? JSONDecoder().decode(Kept.self, from: data),
               read.root == identity, (0...warmFor + stampEvery).contains(now.timeIntervalSince(read.usedAt)) {
                prior = read
            }
            var authored = Set<String>(), edited = Set<String>()
            var held: (drawn: Drawn, changed: Set<String>, pending: Set<String>)?
            var abilities: [String: String]?
            let forms: [String: String]?
            var lines: [String] = []
            do {
                let inventory = try AppActions.checkedInventory(dataRoot: PersistenceCore.defaultDataRoot(), turn: nil)
                authored = Set(inventory.authored.map(\.id))
                if drawn != nil {
                    edited = Set(inventory.authored.filter { changedAbilities.contains($0.tool) }.map(\.id))
                } else {
                    abilities = try? abilityDigests()
                }
                if let prior, let abilities {
                    var unrendered: [String: JSONValue] = [:]
                    let hand = AppToolExecutor.handForms(Set(prior.from), in: inventory.actions, gaps: &unrendered)
                    let door = AppToolExecutor.makeAppToolSchemas(includeDoor: true, hand: AppToolExecutor.handLines(hand, in: inventory.actions, uses: uses))
                    if TurnEngine.toolSchemaFingerprint(door) == prior.digest {
                        let changed = Set(abilities.filter { prior.abilities[$0.key] != $0.value }.keys)
                        let tools = Set(hand.keys.compactMap { AppActions.action($0, in: inventory.actions)?.tool }
                            .filter { ActionCatalog.current.tools[$0] != nil })
                        held = (Drawn(from: Set(prior.from), forms: hand, door: door), changed, tools)
                        edited = Set(inventory.authored.filter { changed.contains($0.tool) }.map(\.id))
                    }
                }
                let verbs = done.union(drawn?.from ?? held?.drawn.from ?? []).union(edited)
                forms = AppToolExecutor.handForms(verbs, in: inventory.actions, gaps: &gaps)
                lines = AppToolExecutor.handLines(forms ?? [:], in: inventory.actions, uses: uses)
            } catch {
                gaps["catalog"] = .string(error.localizedDescription)
                forms = nil
            }
            if !gaps.isEmpty {
                let at = Date()
                TurnTraceBus.fire(TurnTraceEvent(kind: "app.hand", title: "The agent's hand", status: "partial", payload: .object(gaps),
                    createdAt: NativeTimestampFormat.plainZulu(at), ts: at, turn: nil))
            }
            let gapLines = gaps.sorted { $0.key < $1.key }.map { "Hand gap (\($0.key)): \($0.value.foundationObject)" }
            return state.withLock { state in
                let drew: Drawn
                if let first = state.drawn {
                    drew = first
                } else if let held, !state.refused {
                    drew = held.drawn
                    state.drawn = held.drawn
                    state.kept = prior
                    state.pending = held.pending.isEmpty ? nil : held.pending
                    state.changedAbilities = held.changed
                    state.knownAuthored = Set(prior?.authored ?? [])
                } else {
                    let hand = forms ?? [:]
                    let door = AppToolExecutor.makeAppToolSchemas(includeDoor: true, hand: lines)
                    drew = Drawn(from: done, forms: hand, door: door)
                    if forms != nil {
                        state.drawn = drew
                        if gaps.isEmpty, let identity, let abilities {
                            state.kept = Kept(root: identity, from: done.sorted(), digest: TurnEngine.toolSchemaFingerprint(door),
                                abilities: abilities, authored: authored.sorted(), usedAt: .distantPast)
                        }
                    }
                }
                if !authored.isSubset(of: state.knownAuthored) {
                    state.knownAuthored.formUnion(authored)
                    state.current = nil
                }
                let confirmedAppendix: [String]
                if let forms {
                    let extra = forms.sorted { $0.key < $1.key }.compactMap { id, form in
                        drew.forms[id] != form || edited.contains(id) ? form : nil
                    }
                    let removed = state.knownAuthored.subtracting(authored).sorted()
                    confirmedAppendix = [extra.isEmpty ? "" : "Current forms:\n" + extra.joined(separator: "; ") + ".",
                        removed.isEmpty ? "" : "Removed or disabled: " + removed.joined(separator: ", ") + "."].filter { !$0.isEmpty }
                } else {
                    confirmedAppendix = state.confirmedAppendix
                }
                let appendix = (confirmedAppendix + gapLines).joined(separator: "\n")
                let door = drew.door.map {
                    var schema = $0
                    schema.volatileCatalogAppendix = appendix
                    return schema
                }
                if let ticket, forms != nil {
                    state.reads.publish(ticket) {
                        state.confirmedAppendix = confirmedAppendix
                        if gaps.isEmpty { state.current = (done, door) }
                    }
                }
                if let ticket { state.reads.retire(ticket) }
                return door
            }
        }
    }

    static func handLines(_ forms: [String: String], in inventory: [AppAction], uses: [String: Int]) -> [String] {
        let most = Set(forms.keys.filter { uses[$0, default: 0] > 0 }.sorted { (uses[$0] ?? 0, $1) > (uses[$1] ?? 0, $0) }.prefix(24))
        return forms.sorted { $0.key < $1.key }.map { id, form in
            most.contains(id) ? form + (AppActions.action(id, in: inventory)?.answering ?? "") : form
        }
    }

    static func handForms(_ done: Set<String>, in inventory: [AppAction], gaps: inout [String: JSONValue]) -> [String: String] {
        var seen = Set<String>()
        var forms: [String: String] = [:]
        for id in Set(AppActions.bornKnowing).union(done).sorted() {
            guard let action = AppActions.action(id, in: inventory), seen.insert(action.id).inserted else { continue }
            do {
                forms[action.id] = try action.arguments.projection(action).form.get()
            } catch { gaps[action.id] = .string(error.localizedDescription) }
        }
        return forms
    }

    private static func makeAppToolSchemas(includeDoor: Bool, hand: [String] = []) -> [LLMToolSchema] {
        let fieldsSchema = ToolSchema.obj([("type", .array([.string("object"), .string("string")])),
            ("additionalProperties", .object(["type": .array([.string("string"), .string("number"), .string("boolean")])])),
            ("description", .string("""
                Fields by shown label/row: {\"Email\":\"a@b.com\",\"Country\":\"Canada\",\"Remember me\":true} or \"Email: a@b.com; Country: Canada\".
                """))])
        let submitSchema = ToolSchema.obj([("type", .array([.string("string"), .string("boolean")])),
            ("description", .string("After fill: button label/row to click, or true for Enter in the last field."))])
        let snapshotDefault = "Optional; defaults to this tab's last-read page."

        let door: [LLMToolSchema] = !includeDoor ? [] : [
            LLMToolSchema(
                name: "app",
                toolClass: .read, capabilities: [.appDataWrite, .safeRead, .toolCall],
                description: """
                    NativeAgent itself, worked in process: my home, its pages, settings and buttons, and everything the agent can do. Nothing comes forward on the \
                    user's screen unless an action says screen. {} is my home first, where the agent left off (open agent windows, work in progress, what waits \
                    and what arrived, each with a name like desk.4, mail or an agent's name), then a line per page and the action ids that work on every \
                    page. item alone opens a name or ref from home or one of its rooms; its text or fields go in args. page (+item) reads one: what it shows, \
                    its settings, its version, and its action ids, with item:\"actions\" reading them as id(args) label → what it answers; the user's ones say why and where \
                    they do them. action + args does one; \
                    the receipt says what changed and what else the app did. preview:true performs no proposed effects: native preflight reports checks, \
                    would_card and approver; authored previews admit the ability and run reads that leave no usage or read marks. Writes stay previewed. Resume preview only inspects stopped work; script \
                    previews describe only calls reached. expected_version refuses if the page changed since that read. find takes words (\"disconnect \
                    telegram\") and returns matching pages and actions, one line each as id(args) label → what it answers; an action id named in the words (\"mail.search\") \
                    returns its args_schema and example. Before answering about my own pages, parts or permissions, read home or use find, which also \
                    shows what an action returns. A read costs nothing: run it rather than offer it. script runs a JavaScript function body that finishes a task in one call; app.* calls return \
                    synchronously and top-level await is not supported: app.<page>.<action>(args) for any action, as app.inbox.archive({ids, reason}), plus \
                    app.read(page, item) (a home item opens only outside a script), app.find(words) and app.log(text); return what you want back. An answer r is the whole result, its fields \
                    as its action line names them after the arrow, and carries r.form: form.value is its answer field (form.covers names it): the declared one, else \
                    the one field holding its rows, else r itself; form.complete says whether it is whole (true, false, or null when its owner gives no verdict) with \
                    form.why, and while form.next is set r.more() reads the next part, so one script reads to the end and decides. \
                    app.past(\"<action>\") is your newest landed call of that action as a value (args, at); .again({changes}) makes it again. A script that did \
                    the work and checked it can end the turn in your own words: return {say: \"<the answer>\"}, built from what came back; when every \
                    call landed and nothing waits on anyone the words are said and the turn closes with no further round, otherwise the result comes \
                    back to you. Leave say out when you need to look first. Each call \
                    passes the turn's gates and gets its own ledger row. A call needing approval waits for the card: approved returns its real result. A call \
                    that fails or is declined throws AppError (reason, receipt), which code can catch and continue; one that ran with its \
                    effect unconfirmed throws with answer, what it returned. When \
                    your own code throws a TypeError after calls landed, the result's answered names, by field, what each call answered. A shell or bash command that ran has \
                    answered: exit_code, stdout, stderr and timed_out come back as data whatever the exit code; it throws only when the command didn't run. \
                    card.request waits and returns the user's answer. Full Mac writes need no approval card. User-only or blocked calls still stop at that \
                    line; earlier calls stay done.\u{20}
                    """
                    + "Permitted reads need no permission: do them. mac.go opens apps, files and folders; content readers only read. "
                    + """
                        One action uses app {action:\"files.read\",args:{path:\"README.md\"}}. Put its arguments inside args; page selects a reader, not an \
                        action id. find always discovers actions, including with page:\"home\"; use work.context {query} or chat.search {query} for saved \
                        work and history. These are the actions to call straight, in the form this build takes them, * marking a required argument and → what the \
                        agent's most used ones answer; \
                        find is for anything not here:\u{20}
                        """ + hand.joined(separator: "; ") + ".",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("page", ToolSchema.strSchema("""
                            A page id from {}, such as inbox, chat or providers. A user's message that begins \"About <page> (page:…):\" was \
                            sent from that page, about it.
                            """)),
                        ("item", ToolSchema.strSchema("""
                            With page: one thing on it, a note id on inbox or a conversation id on chat; actions reads full action signatures when the page \
                            returns a compact catalog. Alone: a name or ref from home or its rooms (desk.4, mail.N, an agent's name), with args {text, \
                            conversation?, expects_reply?} for an agent message; named fields use an action's args.
                            """)),
                        ("action", ToolSchema.strSchema("An action id from a read, such as inbox.archive.")),
                        ("args", DoorFieldDescriptor.openObject("args", reason: "The selected action owns its fields.",
                            description: """
                                          The action's arguments by name, as its id(args) line shows; for a home item, text or fields. For a read or a folded \
                                          action, a list where it takes one value (handle:[…]) runs it once per value; any other change takes actions:[…].
                                          """, values: .implicit).schema),
                        ("actions", ToolSchema.obj([("type", .string("array")), ("items", DoorFieldDescriptor.openObject("actions", reason: "Each step is a door call.", values: .implicit).schema), ("maxItems", .int(Int64(
                            AppScriptRunner.actionLimit))),
                                         ("description", .string("""
                                             Many calls in one, in order: each {action, args}, {page[, item]} or {item}, so several pages or items are one \
                                             call, and a whole deed you already know is one call. Each reports itself with its own receipt. Nothing is built \
                                             on a surprise, and nothing the user asked for waits on a step they did not: a step the gate refuses or files on \
                                             a card is reported in its place and the steps after it still run, while after a step that fails, waits in place \
                                             on the user, or does not come back as you said, later changes do not run and later reads still do; the result \
                                             names that step, what was there, and what did not run. A step may \
                                             add expect, what must come back, as a shape laid over its result: text is met by containing it, a number or \
                                             true/false by equality, null by nothing being there (missing, null or empty), {exactly: v} by the whole value, {not: shape} by the shape \
                                             not being met. "non-empty" means any present value and "any" means anything. Another bare string is looked for in what \
                                             came back, never in your own arguments. Omit expect when you have no result to check. An argument value, \
                                             or a step's page, item, find or expected_version, can use {found: "2.rows.0.id"} to take that value from step 2's result \
                                             (steps count from 1; or name a step with as: "list" \
                                             and write list.rows.0.id); a value that is not there stops the deed at that step. {only: "2.rows.id"} is found that \
                                             stops unless the last list on its path holds exactly one, is not indexed, and has no more pages behind it; expect {count: N} is a list's length when the result has no count of its own. cleanup: true marks a step that \
                                             puts back what the deed moved; it can run past a stopped deed step, not after the user stops the turn. \
                                             preview and expected_version beside it apply to each, a write's new version passing to the next on its page. \
                                             then_say beside it carries your closing words. To compute \
                                             on a result or glue text, use script.
                                             """))])),
                        ("expect", ToolSchema.obj([
                            ("description", .string("""
                                Required with action and then_say: the expected result shape, as for a step in actions. "non-empty" means any present value and "any" means anything.
                                """)),
                            ("anyOf", .array(["object", "string", "number", "boolean", "null"].map { .object(["type": .string($0)]) }
                                + [.object(["type": .string("array"), "items": .object([:])])])),
                        ])),
                        ("then_say", ToolSchema.strSchema("""
                            When the result only needs reporting, give the action an expect and put your answer here, with {slots} filled from the \
                            result using with (step 1). In a batch, a read may omit expect when a later completed step uses its result in an argument \
                            or address through found or only. Give every other step its own expect. Beside a script that only reads, the words stand \
                            when every call it made came back fresh and whole; with takes each {slot} from a call's own result by its number in the order \
                            the script made them (2.title), never from what the script computed, and with one call {slot} is 1.<slot>. \
                            If the expectations hold and the deed can close, \
                            the turn finishes in one pass. Words on a read stand only when with carries what it read. Leave the answer open when you need \
                            to interpret the result.
                            """)),
                        ("with", DoorFieldDescriptor.openObject("with", reason: "The selected action owns its fields.",
                            description: """
                                          With then_say: fills its {name} slots, each name: {found: "<step>.<path>"} or {only: …} taking a short value (a number, \
                                          true/false or one line of text) from what came back; beside a script, the step is the number of the call it made, counting from 1. \
                                          From a read with more behind it or begun partway, an item's fields stand; only, and a number the read gives about itself (a count, a total), do not.
                                          """, values: .implicit).schema),
                        ("preview", ToolSchema.boolSchema("""
                            With action or script: report proposed effects without performing them; authored reads run live, resume only inspects. Native \
                            preflight reports checks, would_card and approver. Script previews describe only calls reached.
                            """)),
                        ("expected_version", ToolSchema.strSchema("""
                            With action: the version a read returned. Refused, with nothing done, if that page changed since. It hashes the page's own \
                            content, settings and items, never the conversation or account lists a read adds beside them, so a page changed and changed \
                            back has its old version again.
                            """)),
                        ("because", ToolSchema.strSchema("""
                            With action: for setting.set in a turn the user did not start, the request it answers, quoted (three words or more) from \
                            a person or trusted agent in this conversation. In a turn the user started nothing is needed: what they asked decides \
                            every change that is theirs (a lever, a widening, an owner_only setting), with no card; in any other turn those ask them.
                            """)),
                        ("step", ToolSchema.strSchema("""
                            This step in your own words, one line of at most 80 characters (Reading the disks, Drafting the reply): the user sees it \
                            as the step's name in your steps, the Work pane and kit.draw.steps, in place of the action's. On an entry of actions it \
                            names that entry.
                            """)),
                        ("find", ToolSchema.strSchema("""
                            What you want done, in words. Discovers actions on every page, including home, one line each as id(args) label → what it answers, with the best \
                            match's example. result_schema shows what an action returns. Name its id for its args_schema and example. Actions may carry gave_back: the \
                            shapes its results had the last times you called it, keyed by the arguments you gave (keys and types only, merged over from_calls \
                            calls: key? was not always there, a|b is a type that varied). Search history explicitly with \
                            work.context or chat.search.
                            """)),
                        ("script", ToolSchema.strSchema("""
                            JavaScript function body: app.* calls return synchronously; top-level await is not supported. No direct network or file APIs; use \
                            eligible app actions. Up to 512 KB, 50 actions and 100 reads. A 60-second no-progress window renews after each non-state host \
                            reply; time waiting on host calls does not count. Even on error, find read handles in observations. This turn, \
                            app.result.page({result_handle:name}).value reuses it. Call the source for a fresh read.
                            """)),
                    ],
                    required: []
                )
            ),
        ]
        if includeDoor { return door }
        return [
            LLMToolSchema(
                name: "chat_reply",
                toolClass: .send, capabilities: [.externalSend, .toolCall],
                description: """
                    Reply to an exact opened human conversation's saved destination; the chat read binds its conversation/latest message. Creates no user \
                    turn or foreground-chat change. Answer the active conversation normally. Never automatically resend uncertain delivery.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("conversation_session_id", ToolSchema.strSchema("Exact conversation id from app {page:\"chat\", item}.")),
                    ("last_message_id", ToolSchema.strSchema("Exact last_message_id from the opened conversation; changed conversations must be read again.")),
                    ("text", ToolSchema.strSchema("The assistant reply, up to 16000 characters."))
                ], required: ["conversation_session_id", "last_message_id", "text"])
            ),
            LLMToolSchema(
                name: "browser.status",
                toolClass: .read,
                description: "Whether my own built-in browser (the NativeAgent Browser window, not Chrome) is open, what page it shows, and its recent runs.",
                parametersJSON: ToolSchema.params(properties: [], required: [])
            ),
            LLMToolSchema(
                name: "browser.open_url",
                toolClass: .read, capabilities: [.networkRead, .toolCall],
                description: "Open an http/https URL in the visible NativeAgent Browser and record a browser run receipt.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("url", ToolSchema.strSchema("HTTP or HTTPS URL to open.")),
                        ("capture_source", ToolSchema.boolSchema("After navigation, capture visible page text to a source receipt. Defaults false.")),
                        ("capture_screenshot", ToolSchema.boolSchema("After navigation, capture a PNG screenshot receipt. Defaults false.")),
                        ("dry_run", ToolSchema.boolSchema("If true, only record a dry-run browser receipt. Defaults false.")),
                    ],
                    required: ["url"]
                )
            ),
            LLMToolSchema(
                name: "browser.read_text",
                toolClass: .read,
                description: "Read visible page text from the current NativeAgent Browser page and persist a source receipt. Current page must be http/https.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("dry_run", ToolSchema.boolSchema("If true, record a dry-run receipt without reading the page. Defaults false.")),
                    ] + ToolSchema.senseViewProperties,
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.read_links",
                toolClass: .read,
                description: "Read links from the current NativeAgent Browser page and persist a link-source receipt. Current page must be http/https.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("dry_run", ToolSchema.boolSchema("If true, record a dry-run receipt without reading links. Defaults false.")),
                    ] + ToolSchema.senseViewProperties,
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.screenshot",
                toolClass: .read,
                description: """
                    Capture a PNG screenshot from the current NativeAgent Browser page and persist a screenshot receipt. Current page must be http/https.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("dry_run", ToolSchema.boolSchema("If true, record a dry-run receipt without capturing an image. Defaults false.")),
                    ],
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_status",
                toolClass: .read,
                description: """
                    Whether the user's Chrome is connected through its extension and which Chrome tabs are mine in the NativeAgent group. released lists the last eight tabs that \
                    stopped being mine in this app run, with their reason, time and URL.
                    """,
                parametersJSON: ToolSchema.params(properties: [], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_reload_extension",
                toolClass: .write, capabilities: [.safeRead, .toolCall],
                description: "Quietly reload the extension that controls my Chrome tabs. The NativeAgent group tabs stay open. Returns the reconnect receipt or failure.",
                parametersJSON: ToolSchema.params(properties: [("dry_run", ToolSchema.boolSchema(
                    "Describe current connection without reloading the extension."))], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_setup",
                toolClass: .write, capabilities: [.axInjection, .outsideAppDataWrite, .toolCall],
                description: """
                    Set up the extension for Chrome tab control and verify it connects. Opens Chrome in front, turns on Developer mode and loads the \
                    bundled extension. Existing Trust and macOS grants apply.
                    """,
                parametersJSON: ToolSchema.params(properties: [("dry_run", ToolSchema.boolSchema(
                    "Describe current connection without preparing files or opening apps."))], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_close_tab",
                toolClass: .write, capabilities: [.appDataWrite, .toolCall],
                description: """
                    Close a Chrome tab I opened (mine, in the NativeAgent group). Omit tab_id for this conversation's tab. The user's own tabs cannot be closed.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                    ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema(
                        "Optional observed user sequence; omit to use the current page's sequence."))),
                ], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_look",
                toolClass: .read,
                description: """
                    Look at the current picture of my Chrome tab without activating or moving it. Internal pages return \
                    one line with their title, URL and no-reader reason (read_mode none), without a picture attempt. Omit tab_id for this conversation's tab. \
                    The user's tabs cannot be looked at.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                ], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_navigate",
                toolClass: .read, capabilities: [.networkRead, .toolCall],
                description: """
                    Open a URL in my Chrome tab or in a new background Chrome tab with new_tab:true. By default, reuses this conversation's last tab \
                    if it is still in the NativeAgent group or opens one there. The user's tabs are never used. Chrome's exact document and landed URL \
                    identify arrival, including internal pages and PDFs. Returns main content \
                    as numbered rows, or the displayed picture with a no-DOM note for PDFs/pages without DOM access; PDF text remains unavailable \
                    from this picture reader. Internal pages return one title/URL/no-reader line with read_mode none. Unsupported schemes such as \
                    javascript: and data: refuse \
                    before any tab changes. new_tab:true opens another inactive tab in the NativeAgent group, leaving the user's focus alone; omit tab_id. Reads \
                    wait for readable main content. Stop cancels the wait. url back/forward moves through this tab's history. \
                    fields + submit fills/sends a form in this call.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("url", ToolSchema.strSchema("HTTP(S) destination, or back / forward to go through this tab's history like the Back button.")),
                        ("new_tab", ToolSchema.boolSchema("Open another background tab in the NativeAgent group. Omit tab_id; requires a destination URL.")),
                        ("find", ToolSchema.strSchema("Start the returned read at the first element containing this text, ignoring case.")),
                        ("fields", fieldsSchema),
                        ("submit", submitSchema),
                        ("scope", ToolSchema.enumStringSchema(["main_content", "page"],
                            "Returned page: main_content (default) or page to include the site's nav.")),
                    ] + ToolSchema.senseViewProperties,
                    required: ["url"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_snapshot",
                toolClass: .read,
                description: """
                    Read my Chrome tab when its main content arrives. Stop cancels the wait. Read in order, including inline links. \
                    Main content precedes sidebars; every frame's content precedes overlays. Pagination supplies has_more and next; partial names an unread \
                    part and its cause. Consent is never dismissed. Images/charts are named in place with size; \
                    chrome.look shows the picture. Internal pages \
                    return one title/URL/no-reader line with read_mode none. Other pages and PDFs without DOM access return the displayed picture with \
                    read_mode picture and an explicit reason; PDF text remains unavailable from this picture reader. DOM reads carry url, title, snapshot_id, \
                    version, captured_at, bytes and has_more; act with node_id (row number as a string or label). Read folded sections with the supplied more \
                    address; scrolling remains an action. scope page adds site nav.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional user-sequence proof from the Chrome reader."))),
                        ("max_nodes", ToolSchema.intSchema("Maximum rows, 1 through 2000; default 400.")),
                        ("max_text_chars", ToolSchema.intSchema(
                            "Maximum readable text characters, 1 through 200000; default 32000. Transport stays bounded to 1000000 UTF-8 bytes.")),
                        ("find", ToolSchema.strSchema("Start at the first element containing this text, ignoring case. Omit more; an unobserved match is limited to the rendered material walked.")),
                        ("scope", ToolSchema.enumStringSchema(["page", "main_content"], """
                            Rendered page or main_content: declared main regions, else article bodies, else the document body, excluding navigation. Reports \
                            when no main/article region was declared; scope page includes navigation.
                            """)),
                        ("more", ToolSchema.strSchema("""
                            The supplied More address (the more string in next); names its own tab and document, so tab_id need not be repeated. Continues \
                            the rendered content without scrolling and follows an unchanged content anchor when layout moves.
                            """)),
                    ] + ToolSchema.senseViewProperties,
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_click",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                description: """
                    Click one row in my Chrome tab with node_id: a row number as a string (\"73\") or its label (\"Sign in\"). Waits for any \
                    navigation it starts and returns the fresh page; no snapshot call needed.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Row number from the page, or the row's label.")),
                    ],
                    required: ["node_id"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_media",
                toolClass: .write, capabilities: [.safeRead, .toolCall],
                description: """
                    Play, pause or seek the first audio/video in my Chrome tab, and only that player. Reports paused state, current time and whether the \
                    player confirmed it: playback advancing, the pause holding, the seek landing.Resume uses play; stop-playing uses pause.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                    ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema(
                        "Optional observed user sequence; omit to use the current tab's sequence."))),
                    ("operation", ToolSchema.enumStringSchema(["play", "pause", "seek"], "Media operation.")),
                    ("seconds", .object(["type": .string("number"), "minimum": .int(0), "description": .string(
                        "Nonnegative playback position in seconds; required for seek.")])),
                ], required: ["operation"])
            ),
            LLMToolSchema(
                name: "browser.chrome_scroll",
                toolClass: .read,
                description: """
                    Scroll my Chrome tab or a scrollable row by delta_y pixels. Returns newly visible rows, distance moved and remaining below; explicitly \
                    reports no movement.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema("""
                            Snapshot id when targeting a node. For page scrolling omit both optional IDs or supply both as empty strings.
                            """)),
                        ("target_node_id", ToolSchema.strSchema("Optional scrollable node id. Node scrolling requires both exact IDs from a fresh snapshot.")),
                        ("delta_x", ToolSchema.intSchema("Horizontal scroll delta.")),
                        ("delta_y", ToolSchema.intSchema("Vertical scroll delta.")),
                    ],
                    required: ["delta_y"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_fill",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                description: """
                    Fill a form in my Chrome tab: fields {label or row: value} sets text boxes/selects/checkboxes in page order, then submit clicks a button \
                    (true presses Enter). Finds all fields before typing. For one row use node_id + value. Returns filled fields and, on success, a fresh \
                    page. A stale or failed attempt stops without retry; read the tab again before continuing and do not repeat fields already sent.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("fields", fieldsSchema),
                        ("submit", submitSchema),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("One editable row: its number or label.")),
                        ("value", ToolSchema.strSchema("Replacement text for node_id, at most 50000 characters.")),
                    ],
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_type",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                description: """
                    Append text to a sequential text-editing row (number or label) in my Chrome tab through Chrome's trusted input, up to 20 s. Returns \
                    acknowledged input progress, the actual field readback and the fresh page. Assess changed-by-page text before continuing; never automatically replay \
                    uncertain input. Atomic date/time/color/range/file controls use fill.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Editable row: its number or label.")),
                        ("text", ToolSchema.strSchema("Text to append, at most 50000 characters.")),
                        ("delay_ms", ToolSchema.intSchema("Optional delay between characters, 0 through 250 milliseconds.")),
                    ],
                    required: ["node_id", "text"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_select",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                description: "Choose options in a select row in my Chrome tab by value or label (shown as label=value, * selected). Returns the fresh page.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Select row: its number or label.")),
                        ("values", ActionDescriptor.stringArraySchema(
                            "Option values or labels; single-select rows take exactly one.", minItems: 1, maxItems: 100)),
                    ],
                    required: ["node_id", "values"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_keypress",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                description: """
                    Press a key or chord in a row (number or label) in my Chrome tab: Enter, Tab, Escape, arrows, a single character like j or /. To move down the page use \
                    browser.chrome_scroll; to go back, browser.chrome_navigate{url:\"back\"}. Verified by what changed; returns the fresh page.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Row to press in: its number or label.")),
                        ("key", ToolSchema.strSchema("""
                            Enter, Tab, Shift+Tab, Escape, ArrowDown/Up/Left/Right, Home, End, PageUp, PageDown, Backspace, Delete, Space, Control+A, Meta+A, \
                            or one character (j, k, /).
                            """)),
                    ],
                    required: ["node_id", "key"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_set_checked",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                description: "Set a checkbox, radio or switch row in my Chrome tab on or off (idempotent). Returns the fresh page.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Checkable row: its number or label.")),
                        ("checked", ToolSchema.boolSchema("Exact checked state to apply.")),
                    ],
                    required: ["node_id", "checked"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_double_click",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                description: "Double-click a row (number or label) in my Chrome tab. Verified by what changed; returns the fresh page.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Row: its number or label.")),
                    ],
                    required: ["node_id"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_drag",
                toolClass: .write,
                description: """
                    Drag a drag-advertising node onto a drop-advertising node in one exact fresh snapshot/frame of my Chrome tab. Uses synthetic HTML events and page \
                    DataTransfer handlers without activating the tab. Target must accept dragover. dropDispatched does not prove success; check returned \
                    page. No OS/file dragging or pointer-only canvas gestures. Never automatically retry unknown outcomes.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema("Fresh snapshot containing both endpoints.")),
                        ("node_id", ToolSchema.strSchema("Source row number or label advertising drag.")),
                        ("target_node_id", ToolSchema.strSchema("Target row number or label advertising drop; acceptance is checked during the operation.")),
                    ],
                    required: ["snapshot_id", "node_id", "target_node_id"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_wait",
                toolClass: .read,
                description: """
                    Wait up to 10 s for my Chrome tab to settle or a row to become visible/hidden/enabled/disabled. Returns the page as it reads when the wait \
                    ends. Rarely needed: acts already wait for navigation.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", ToolSchema.nullable(ToolSchema.intSchema("Omit for this chat's tab, or name one of the NativeAgent group tabs."))),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("condition", ToolSchema.enumStringSchema(["element_state", "navigation_settled"], "Wait condition.")),
                        ("snapshot_id", ToolSchema.strSchema("Exact current snapshot id for element_state.")),
                        ("node_id", ToolSchema.strSchema("Row number or label that advertised wait for element_state.")),
                        ("state", ToolSchema.enumStringSchema(["visible", "hidden", "enabled", "disabled"], "Required element state.")),
                        ("timeout_ms", ToolSchema.intSchema("Bounded timeout from 100 through 10000 milliseconds. Defaults 5000.")),
                        ("settle_ms", ToolSchema.intSchema(
                            "Required content quiet interval, 0 through 2000 milliseconds (minimum 350); ad/whole-DOM churn does not reset it.")),
                    ],
                    required: ["condition"]
                )
            ),
        ]
    }
}
