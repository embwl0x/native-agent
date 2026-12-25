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
        struct Form: Sendable {
            let call: String
            var answer = ""
        }
        struct Drawn: Sendable {
            let from: Set<String>
            let forms: [String: Form]
            let door: [LLMToolSchema]

            init(from: Set<String>, forms: [String: Form]) {
                self.from = from
                self.forms = forms
                let lines = forms.sorted { $0.key < $1.key }.map { $0.value.call + $0.value.answer }
                door = AppToolExecutor.makeAppToolSchemas(includeDoor: true, hand: lines)
            }
        }
        struct Kept: Codable, Sendable {
            var root: String
            var from: [String]
            var answers: [String]?
            var digest: String
            var stamps: [String: String]
            var usedAt: Date
        }
        struct State {
            let reads = LatestRead()
            var drawn: Drawn?
            var kept: Kept?
            var pending: Set<String>?
            var refused = false
            var changedAbilities = Set<String>()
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

        static func forms(in schemas: [LLMToolSchema]) -> [String: Form] {
            guard let app = schemas.first(where: { $0.name == "app" }), let drawn = state.withLock({ $0.drawn }),
                  drawn.door.first?.description == app.description else { return [:] }
            return drawn.forms
        }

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

        static func door() -> [LLMToolSchema] {
            _ = hearing
            var gaps: [String: JSONValue] = [:]
            let (done, uses, drawn, refused, changedAbilities, cached, ticket) = state.withLock { state in
                let done: Set<String>, uses: [String: Int]
                do {
                    let lane = TurnTracePersistLane()
                    let read = (try lane.doneVerbs(), state.drawn == nil ? try lane.doneUses() : [:])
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
            var edited = Set<String>()
            var held: (drawn: Drawn, changed: Set<String>, pending: Set<String>)?
            var stamps: [String: String]?
            let forms: [String: Form]?
            do {
                let inventory = try AppActions.checkedInventory(dataRoot: PersistenceCore.defaultDataRoot(), turn: nil)
                if drawn != nil {
                    edited = Set(inventory.authored.filter { changedAbilities.contains($0.tool) }.map(\.id))
                } else {
                    stamps = try? AbilityStore(dataRoot: PersistenceCore.defaultDataRoot()).stamps()
                }
                if let prior, let stamps {
                    var unrendered: [String: JSONValue] = [:]
                    let hand = AppToolExecutor.handForms(Set(prior.from), in: inventory.catalogue, uses: uses, answers: prior.answers, gaps: &unrendered)
                    let restored = Drawn(from: Set(prior.from), forms: hand)
                    if TurnEngine.toolSchemaFingerprint(restored.door) == prior.digest {
                        let changed = Set(stamps.filter { prior.stamps[$0.key] != $0.value }.keys)
                        let tools = Set(hand.keys.compactMap { inventory.catalogue.action($0)?.tool }
                            .filter { ActionCatalog.current.tools[$0] != nil })
                        held = (restored, changed, tools)
                        edited = Set(inventory.authored.filter { changed.contains($0.tool) }.map(\.id))
                    }
                }
                let verbs = done.union(drawn?.from ?? held?.drawn.from ?? [])
                forms = AppToolExecutor.handForms(verbs, in: inventory.catalogue, uses: uses,
                    answers: drawn == nil && held == nil ? nil : [], gaps: &gaps)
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
            let offered: [LLMToolSchema]? = state.withLock { state in
                if held != nil, state.drawn == nil, state.refused {
                    if let ticket { state.reads.retire(ticket) }
                    return nil
                }
                let drew: Drawn
                if let first = state.drawn {
                    drew = first
                } else if let held, !state.refused {
                    drew = held.drawn
                    state.drawn = held.drawn
                    state.kept = prior
                    state.pending = held.pending.isEmpty ? nil : held.pending
                    state.changedAbilities = held.changed
                } else {
                    drew = Drawn(from: done, forms: forms ?? [:])
                    if forms != nil {
                        state.drawn = drew
                        if gaps.isEmpty, let identity, let stamps {
                            let answers = drew.forms.filter { !$0.value.answer.isEmpty }.keys.sorted()
                            state.kept = Kept(root: identity, from: done.sorted(), answers: answers, digest: TurnEngine.toolSchemaFingerprint(drew.door),
                                stamps: stamps, usedAt: .distantPast)
                        }
                    }
                }
                let confirmedAppendix: [String]
                if let forms {
                    let extra = forms.sorted { $0.key < $1.key }.compactMap { id, form in
                        drew.forms[id]?.call != form.call || edited.contains(id) ? form.call : nil
                    }
                    let removed = drew.forms.keys.filter { forms[$0] == nil && gaps[$0] == nil }.sorted()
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
            return offered ?? door()
        }
    }

    static func handForms(_ done: Set<String>, in catalogue: ActionCatalogue, uses: [String: Int],
                          answers: [String]?, gaps: inout [String: JSONValue]) -> [String: Hand.Form] {
        var seen = Set<String>()
        var forms: [String: Hand.Form] = [:]
        for id in Set(AppActions.bornKnowing).union(done).sorted() {
            guard let action = catalogue.action(id), seen.insert(action.id).inserted else { continue }
            do {
                forms[action.id] = Hand.Form(call: try action.arguments.projection(action).form.get())
            } catch { gaps[action.id] = .string(error.localizedDescription) }
        }
        let most = answers ?? Array(forms.keys.filter { uses[$0, default: 0] > 0 }.sorted {
            (uses[$0] ?? 0, $1) > (uses[$1] ?? 0, $0)
        }.prefix(24))
        for id in most { forms[id]?.answer = catalogue.action(id)?.answering ?? "" }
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
        let onlyInside = "true presses only if nothing leaves the page by it; otherwise it comes back with sets_off and nothing is sent."

        let door: [LLMToolSchema] = !includeDoor ? [] : [
            LLMToolSchema(
                name: "app",
                toolClass: .read, capabilities: [.appDataWrite, .safeRead, .toolCall],
                whose: .own,
                description: """
                    NativeAgent. Nothing comes forward on the user's screen unless an action says screen. Use the user's language for steps, notes, titles, reminders and notifications unless asked otherwise.
                    READ. {} is home: where I left off, what waits and what arrived, pages and common actions. page (+item) reads content, settings, version \
                    and action ids. Check home or find before answering about my pages, parts or permissions.
                    DO. {action:"files.read",args:{path:"README.md"}}. Receipts say what changed. Send independent reads together in one reply, a sequence \
                    in actions, a call that needs another's result in script. Readers only read. work.context {query} \
                    searches saved work, chat.search {query} conversations. When one call suffices, send the closing words with it as say.
                    SHOW. reply.attach {image|path|ref} puts a picture or file in this reply. On Mac and phone, pane.show {view:"face",id,face or code,reads} \
                    draws a view in chat, a still on the phone. {of} alone watches on the card. See chat item guide:pane.show. \
                    On request only, page.show opens a Mac page or HUD chat, pane.show {view:"make",ref} opens a Mac piece, mac.go {name,front:true} \
                    brings an app, file or URL forward. URLs open in Chrome where the Mac has it unless app is given. Check visibility.
                    SCRIPT. Call any action as app.<page>.<action>(args), e.g. \
                    app.inbox.archive({ids, reason}); also app.read(page, item) (on home, a record by its name), app.find(words) and app.log(text). \
                    Calls answer at once; there is no top-level await. An answer r has the fields its action line names after the arrow, \
                    and r.form: form.value is the declared answer or the one field holding its rows, else r; form.complete is true, false or null (its owner \
                    does not say), with form.why; while form.next is set (a web page, a provider's own pages, more than a script can hold) r.more() reads the next part. app.past("<action>") is your newest landed call of \
                    that action (args, at) and .again({changes}) repeats it. An answer built from what came back is returned as \
                    {say: "<the answer>"}, judged as say beside the call is.
                    Each call in a script passes the turn's gates. One that needs approval waits for the card, and card.request \
                    for the user's answer; both return the real result. One that fails or is declined throws AppError (reason, receipt), which code can \
                    catch; one that ran with its effect unconfirmed throws with answer, what it returned. A shell or bash command that ran always returns \
                    exit_code, stdout, stderr and timed_out. Calls that are the user's or blocked stop there; earlier ones stay done.
                    What I come back to, called directly (* required, → answer). find brings the rest:\u{20}
                    """ + hand.joined(separator: "; ") + ".",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("page", ToolSchema.strSchema("Page id from {}. [page:id] or [page:id/item] starts a message about it.")),
                        ("item", ToolSchema.strSchema("""
                            With a page other than home: one thing on it to read (a note id on inbox, a conversation id on chat), or actions for its action \
                            signatures. Alone or on home: a name from home or its rooms (desk.4, mail.N, an agent's name), which opens, or does what it \
                            names, at once; args {text, conversation?, expects_reply?} messages an agent. For preview or expected_version use the named action.
                            """)),
                        ("action", ToolSchema.strSchema("An action id, such as inbox.archive.")),
                        ("args", DoorFieldDescriptor.openObject("args", reason: "The selected action owns its fields.",
                            description: """
                                          The action's arguments by name, as its id(args) line shows; for a home item, text or fields. On a read or a folded \
                                          action, a list where it takes one value (handle:[…]) runs it once per value.
                                          """, values: .implicit).schema),
                        ("actions", ToolSchema.obj([("type", .string("array")), ("items", DoorFieldDescriptor.openObject("actions", reason: "Each step is a door call.", values: .implicit).schema),
                                         ("description", .string("""
                                             Calls you already know, in order: each {action, args}, {page[, item]} or {item}, with its own receipt. One the \
                                             gate refuses or files on a card is reported and the rest still run. After one that fails or waits on the user, \
                                             later changes do not run and later reads do; the result names it and what did not run. preview and \
                                             expected_version beside it apply to each, a write's new version passing to the next on its page. To use, check \
                                             or answer from a result, write a script.
                                             """))])),
                        ("preview", ToolSchema.boolSchema("""
                            With action, actions or script: report the proposed effects, the checks that ran, would_card and approver without performing \
                            them. Reads an ability makes run live and leave no usage or read marks; a resume preview only inspects; a script's covers only the \
                            calls it reached.
                            """)),
                        ("expected_version", ToolSchema.strSchema("""
                            With action: the version a read returned. Refused, with nothing done, if that page's own content, settings or items changed \
                            since; the conversation and account lists a read adds never count.
                            """)),
                        ("because", ToolSchema.strSchema("""
                            For setting.set in a turn the user did not start: the request it answers, quoted (three words or more) from a person or \
                            trusted agent in this conversation. In a turn the user started, leave it out: what they asked decides every change that is \
                            theirs (a lever, a widening, an owner_only setting), with no card; in any other turn those ask them.
                            """)),
                        ("step", ToolSchema.strSchema("""
                            Your words replace the action name for the user. One line, cut to 80 characters. Also on each entry of actions.
                            """)),
                        ("say", ToolSchema.strSchema("""
                            Your closing words for a call, a list or a script that changes something: say this if all of it lands ("I'll remind you at \
                            nine."). Said, they end the turn. Anything unexpected (a failure, a card, a part undone, an act that cannot be undone, a new \
                            message, another call of the same reply without words of its own) and nothing is said: the result comes back with why. An \
                            answer that depends on what a call returns waits for it. It goes beside args, never in them: queue.add's own say is what is \
                            said at its moment.
                            """)),
                        ("find", ToolSchema.strSchema("""
                            Words or action ids. The first match has an example. An id gives args_schema and returns \
                            (answer fields, key? may be missing, each kind spelled out once). A thing one action gave can be passed whole where another takes its id.
                            """)),
                        ("script", ToolSchema.strSchema("""
                            JavaScript function body, 512 KiB, no direct network or file API. Stops after 60 s stalled outside calls. List reads give all \
                            matches up to the requested limit, except ranked or paged sources. What an \
                            earlier script this turn read is a value here, reads['o1a2b3c-4'], under the name its receipt gives; call its \
                            source for a fresh one.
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
                whose: .own,
                description: """
                    Reply in a conversation with a person; the exact opened one, at its saved destination; the chat read binds its conversation/latest message. Creates no user \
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
                whose: .own,
                description: "Check my own built-in browser (the NativeAgent Browser window, not Chrome): whether it is open, what page it shows, and its recent runs.",
                parametersJSON: ToolSchema.params(properties: [], required: [])
            ),
            LLMToolSchema(
                name: "browser.open_url",
                toolClass: .read, capabilities: [.networkRead, .toolCall],
                whose: .page,
                description: "Open a local address or a page I built in my own window, the visible NativeAgent Browser, recording a browser run receipt. The web is chrome.navigate where the Mac has Chrome.",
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
                whose: .page,
                description: "Read the page in my own browser; visible text of the current NativeAgent Browser page, persisting a source receipt. Current page must be http/https.",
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
                whose: .page,
                description: "Read the links on the page in my own browser; the current NativeAgent Browser page, persisting a link-source receipt. Current page must be http/https.",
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
                whose: .page,
                description: """
                    Take a picture of the page in my own browser; a PNG of the current NativeAgent Browser page, persisting a screenshot receipt. Current page must be http/https.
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
                whose: .own,
                description: """
                    Check whether the user's Chrome is connected; through its extension, and which Chrome tabs are mine in the NativeAgent group. released lists the last eight tabs that \
                    stopped being mine in this app run, with their reason, time and URL.
                    """,
                parametersJSON: ToolSchema.params(properties: [], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_reload_extension",
                toolClass: .write, capabilities: [.safeRead, .toolCall],
                whose: .own,
                description: "Quietly reload the extension that controls my Chrome tabs. The NativeAgent group tabs stay open.",
                parametersJSON: ToolSchema.params(properties: [("dry_run", ToolSchema.boolSchema(
                    "Describe current connection without reloading the extension."))], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_setup",
                toolClass: .write, capabilities: [.axInjection, .outsideAppDataWrite, .toolCall],
                whose: .own,
                description: """
                    Set up control of Chrome tabs; the extension, verified to connect. Opens Chrome in front, turns on Developer mode and loads the \
                    bundled extension. Existing Trust and macOS grants apply.
                    """,
                parametersJSON: ToolSchema.params(properties: [("dry_run", ToolSchema.boolSchema(
                    "Describe current connection without preparing files or opening apps."))], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_close_tab",
                toolClass: .write, capabilities: [.appDataWrite, .toolCall],
                whose: .own,
                description: """
                    Close a Chrome tab I opened (mine, in the NativeAgent group). Omit tab_id for this conversation's tab. The user's own tabs cannot be closed.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("tab_id", BrowserTab.argument),
                    ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema(
                        "Optional observed user sequence; omit to use the current page's sequence."))),
                ], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_hand_over",
                toolClass: .write, capabilities: [.appDataWrite, .toolCall],
                whose: .own,
                description: """
                    Give my Chrome tab to the user when its page asks for something only they can do (a sign-in, a code, a check that the visitor is a \
                    person), and hold the errand on it. One card tells them on the Mac, phone and Telegram; the errand comes back by itself when the page \
                    opens there or they close the tab, so there is nothing to wait for or ask again in this turn.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("url", ToolSchema.strSchema("The HTTP(S) address the errand needs behind that page.")),
                    ("needs", ToolSchema.strSchema("What the user has to do there, as it follows \"to\": sign in, type the code.")),
                    ("then", ToolSchema.strSchema("The errand's next step in my own words; it is filed on the Desk. Not needed with handle.")),
                    ("handle", ToolSchema.strSchema("desk.N when the errand is already a Desk item; that item waits instead of a new one.")),
                    ("tab_id", BrowserTab.argument),
                ], required: ["url", "needs"])
            ),
            LLMToolSchema(
                name: "browser.chrome_look",
                toolClass: .read,
                whose: .page,
                description: """
                    Look at the current picture of my Chrome tab without activating or moving it. Internal pages return \
                    one line with their title, URL and no-reader reason (read_mode none), without a picture attempt. Omit tab_id for this conversation's tab. \
                    The user's tabs cannot be looked at.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("tab_id", BrowserTab.argument),
                ], required: [])
            ),
            LLMToolSchema(
                name: "browser.chrome_navigate",
                toolClass: .read, capabilities: [.networkRead, .toolCall],
                whose: .page,
                description: """
                    Read in a background tab of Chrome. To show a URL use mac.go {name:url,front:true}. By default, reuses this conversation's last tab \
                    if it is still in the NativeAgent group or opens one there. The user's tabs are never used. Chrome's exact document and landed URL \
                    identify arrival, including internal pages and PDFs. Returns main content \
                    as numbered rows, or the displayed picture with a no-DOM note for PDFs/pages without DOM access; PDF text remains unavailable \
                    from this picture reader. Internal pages return one title/URL/no-reader line with read_mode none. Unsupported schemes such as \
                    javascript: and data: refuse \
                    before any tab changes. new_tab:true opens another inactive tab. Omit tab_id. The \
                    read follows the document to content or load. Stop cancels \
                    the wait. url back/forward moves through this tab's history. \
                    fields + submit fills/sends a form in this call.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("url", ToolSchema.strSchema("Always given: the HTTP(S) destination, or back / forward to go through this tab's history like the Back button.")),
                        ("new_tab", ToolSchema.boolSchema("Open another background tab in the NativeAgent group. Omit tab_id; requires a destination URL.")),
                        ("find", ToolSchema.strSchema("Start the returned read at the first element containing this text, ignoring case.")),
                        ("fields", fieldsSchema),
                        ("submit", submitSchema),
                        ("scope", ToolSchema.enumStringSchema(["main_content", "page"],
                            "Returned page: main_content (default) or page to include the site's nav.")),
                    ] + ToolSchema.senseViewProperties,
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_snapshot",
                toolClass: .read,
                whose: .page,
                description: """
                    Read my Chrome tab now. still_arriving says what is pending. A read never \
                    changes which tab is this chat's: name tab_id to go on with another. Stop cancels the wait. Read in order, including inline links. \
                    Main content precedes sidebars; every frame's content precedes overlays. Partial names an unread \
                    part and its cause. Consent is never dismissed. Images/charts are named in place with size; \
                    chrome.look shows the picture. Internal pages \
                    return one title/URL/no-reader line with read_mode none. Other pages and PDFs without DOM access return the displayed picture with \
                    read_mode picture and an explicit reason; PDF text remains unavailable from this picture reader. Act \
                    with node_id (row number as a string or label). Read folded sections with the supplied more \
                    address; scrolling remains an action. scope page adds site nav.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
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
                whose: .page,
                description: """
                    Click one row in my Chrome tab with node_id: a row number as a string (\"73\") or its label (\"Sign in\"). Returns the fresh page, with choices if the row changed. Where I must ask before sending, a click that sends, buys, \
                    deletes or signs in raises the card itself, with what the page shows.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Row number from the page, or the row's label.")),
                        ("only_inside", ToolSchema.boolSchema(onlyInside)),
                    ],
                    required: ["node_id"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_media",
                toolClass: .write, capabilities: [.safeRead, .toolCall],
                whose: .page,
                description: """
                    Play, pause or seek the first audio/video in my Chrome tab, and only that player. Reports paused state, current time and whether the \
                    player confirmed it: playback advancing, the player pausing, the seek landing. Resume uses play; stop-playing uses pause.
                    """,
                parametersJSON: ToolSchema.params(properties: [
                    ("tab_id", BrowserTab.argument),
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
                whose: .page,
                description: """
                    Scroll my Chrome tab or a scrollable row by delta_y pixels. Returns newly visible rows, distance moved and remaining below; explicitly \
                    reports no movement.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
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
                whose: .page,
                description: """
                    Fill a form in my Chrome tab: fields {label or row: value} sets text boxes/selects/checkboxes in page order, then submit clicks a button \
                    (true presses Enter). All fields and the button must be one form; every one is found and checked before typing, and everything asked is read \
                    back right before the send. For one row use node_id + value. Returns what each field holds and, on success, a fresh page. If it \
                    stops it says what was done and why; do not repeat fields already sent. Passwords and one-time codes are the user's to type.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("fields", fieldsSchema),
                        ("submit", submitSchema),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("One editable row: its number or label.")),
                        ("value", ToolSchema.strSchema("Replacement text for node_id, at most 50000 characters; required with node_id. An empty string clears the field; a file field can only be cleared.")),
                    ],
                    required: []
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_type",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: """
                    Append text to a sequential text-editing row (number or label) in my Chrome tab through Chrome's trusted input, up to 20 s. Returns \
                    acknowledged input progress, the actual field readback and the fresh page. Assess changed-by-page text before continuing; never automatically replay \
                    uncertain input. Atomic date/time/color/range/file controls use fill.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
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
                whose: .page,
                description: "Choose options in a select row in my Chrome tab by value, label or label=value (as shown, * selected); words that fit two options are refused.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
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
                whose: .page,
                description: """
                    Press a key or chord in a row (number or label) in my Chrome tab: Enter, Tab, Escape, arrows, a single character like j or /. To move down the page use \
                    browser.chrome_scroll; to go back, browser.chrome_navigate{url:\"back\"}. Verified by what changed; returns the fresh page.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Row to press in: its number or label.")),
                        ("key", ToolSchema.strSchema("""
                            Enter, Tab, Shift+Tab, Escape, ArrowDown/Up/Left/Right, Home, End, PageUp, PageDown, Backspace, Delete, Space, Control+A, Meta+A, \
                            or one character (j, k, /).
                            """)),
                        ("only_inside", ToolSchema.boolSchema(onlyInside)),
                    ],
                    required: ["node_id", "key"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_set_checked",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: "Set a checkbox, radio or switch row in my Chrome tab on or off (idempotent). Returns the fresh page.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Checkable row: its number or label.")),
                        ("checked", ToolSchema.boolSchema("true turns it on, false turns it off.")),
                    ],
                    required: ["node_id", "checked"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_double_click",
                toolClass: .write, capabilities: [.browserInteraction, .toolCall],
                whose: .page,
                description: "Double-click a row (number or label) in my Chrome tab. Verified by what changed; returns the fresh page.",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema(snapshotDefault)),
                        ("node_id", ToolSchema.strSchema("Row: its number or label.")),
                        ("only_inside", ToolSchema.boolSchema(onlyInside)),
                    ],
                    required: ["node_id"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_drag",
                toolClass: .write,
                whose: .page,
                description: """
                    Drag a drag-advertising node onto a drop-advertising node in one exact fresh snapshot/frame of my Chrome tab. Uses synthetic HTML events and page \
                    DataTransfer handlers without activating the tab. Target must accept dragover. dropDispatched does not prove success; check returned \
                    page. No OS/file dragging or pointer-only canvas gestures. Never automatically retry unknown outcomes.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("snapshot_id", ToolSchema.strSchema("Fresh snapshot containing both endpoints.")),
                        ("node_id", ToolSchema.strSchema("Source row number or label advertising drag.")),
                        ("target_node_id", ToolSchema.strSchema("Target row number or label advertising drop; acceptance is checked during the operation.")),
                        ("only_inside", ToolSchema.boolSchema(onlyInside)),
                    ],
                    required: ["snapshot_id", "node_id", "target_node_id"]
                )
            ),
            LLMToolSchema(
                name: "browser.chrome_wait",
                toolClass: .read,
                whose: .page,
                description: """
                    Wait up to 10 s for words to appear in my Chrome tab (text), for a row or region to become visible/hidden/enabled/disabled, to change \
                    or to settle, or for the whole tab to settle. page is the very read that ended the wait. Any outcome but succeeded says what \
                    was not met and still returns the page as last seen. Rarely needed: acts already wait for navigation.
                    """,
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("tab_id", BrowserTab.argument),
                        ("expected_user_sequence", ToolSchema.nullable(ToolSchema.intSchema("Optional; omit."))),
                        ("condition", ToolSchema.enumStringSchema(["element_state", "navigation_settled", "text"], "Wait condition.")),
                        ("snapshot_id", ToolSchema.strSchema("Exact current snapshot id for element_state.")),
                        ("node_id", ToolSchema.strSchema("Row number or label that advertised wait for element_state.")),
                        ("state", ToolSchema.enumStringSchema(["visible", "hidden", "enabled", "disabled", "changed", "settled"], """
                            Required element state. changed: anything in that row or region is different from when the wait began; settled: it changed no more \
                            for settle_ms.
                            """)),
                        ("text", ToolSchema.strSchema("Words the page must show, for condition text.")),
                        ("timeout_ms", ToolSchema.intSchema("Bounded timeout from 100 through 10000 milliseconds. Defaults 5000.")),
                        ("settle_ms", ToolSchema.intSchema(
                            "Quiet interval for navigation_settled and state settled, 0 through 2000 milliseconds.")),
                    ],
                    required: ["condition"]
                )
            ),
        ]
    }
}
