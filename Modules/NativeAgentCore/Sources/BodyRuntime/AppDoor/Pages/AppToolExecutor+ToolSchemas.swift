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
                door = AppToolExecutor.doorSchema(hand: lines)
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
                    if forms != nil, gaps["record"] == nil {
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

    private static func doorSchema(hand: [String]) -> [LLMToolSchema] {
        let home = AgentWorkspace.homeArguments.map { $0 == "text" ? $0 : $0 + "?" }.joined(separator: ", ")
        return [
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
                    SCRIPT. app.<page>.<action>(args), e.g. app.inbox.archive({ids, reason}), app.read(page, item) (on home, a named record), app.find(words), app.log(text). \
                    Synchronous, no top-level await. r has the fields after the action's arrow. r.form.value is the declared answer, its sole rows field or r. \
                    form.complete is true, false or null (unknown), with form.why. While form.next is set, r.more() reads the next part. \
                    app.past("<action>") gives your newest landed call (args, at), .again({changes}) repeats it.
                    Close from results with return {say:"answer"}, checked like say beside the call. For exact whole-number limits let the user slide x. Use stated linear terms in one unit per test. \
                    return {say:{varying:"people",from:45,through:65,at:50,step:1,tests:[{name:"cover costs",unit:"USD",each:12,eachLabel:"ticket",fixed:[["room",-420],["band",-240]]}]}}. Each test needs sum(fixed)+each*x >= 0.
                    Each call passes the turn's gates. Approval waits for the card, card.request for the user's answer. Both return the real result. \
                    Failure or refusal throws AppError (reason, receipt), unconfirmed effects throw with answer. Shell and bash always return exit_code, stdout, stderr and timed_out when run. \
                    User-only or blocked calls stop the script. Earlier calls stay done.
                    What I come back to, called directly (* required, → answer). find brings the rest:\u{20}
                    """ + hand.joined(separator: "; ") + ".",
                parametersJSON: ToolSchema.params(
                    properties: [
                        ("page", ToolSchema.strSchema("Page id from {}. [page:id] or [page:id/item] starts a message about it.")),
                        ("item", ToolSchema.strSchema("""
                            With a page other than home: one thing on it to read (a note id on inbox, a conversation id on chat), or actions for its action \
                            signatures. Alone or on home: a name from home or its rooms (desk.4, mail.N, an agent's name), which opens, or does what it \
                            names, at once; args {\(home)} messages an agent. For preview or expected_version use the named action.
                            """)),
                        ("action", ToolSchema.strSchema("An action id, such as inbox.archive.")),
                        ("args", DoorFieldDescriptor.openObject("args", reason: "The selected action owns its fields.",
                            description: """
                                          Named arguments as shown by id(args), or the Home arguments above. On a read or a folded \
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
    }

    private static let nonDoorSchemas: [LLMToolSchema] = [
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
    ] + browserSchemas
}
