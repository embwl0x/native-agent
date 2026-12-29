import Foundation
import NativeAgentShared
import MacNerves
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `AgentScreen+ContactRooms.swift` | Render contact and helper rooms and conversation tails |

extension AgentScreen {
    static func line(_ at: Date?, _ who: String, _ text: String, now: Date, talk: Bool = true) -> String {
        let suffix = " (unattested)"
        let shown = who.hasSuffix(suffix) ? clip(String(who.dropLast(suffix.count)), 20 - suffix.count) + suffix : clip(who, 20)
        return pad(at.map { age(now.timeIntervalSince($0)) } ?? "", 5) + pad(shown, 10) + said(text, talk: talk)
    }

    private static func said(_ text: String, talk: Bool = true) -> String { clip(talk ? sentence(text) : text, 80) }


    static func helperRoom(workspace: WorkspaceOperation, _ id: UUID, dataRoot: URL, person: String, now: Date) -> String? {
        do {
            let bot = try BotDefinitionStore(dataRoot: dataRoot).get(id)
            let slug = try withNames(workspace: workspace, dataRoot) { $0.slug(id: "bot:" + id.uuidString, name: bot.name) }
            let shelf = ShelfStore(dataRoot: dataRoot)
            let running = try BotRunQueue(dataRoot: dataRoot).activeOrQueuedIDs().contains(id)
            let cadence = bot.scheduleWords
            let entries = try (shelf.entriesByBot()[id] ?? []).sorted { $0.runAt > $1.runAt }
            let standing = HelperStanding(entries, assignment: bot.briefVersion)
            let state = helperState(bot, standing: standing, running: running, person: person, now: now)
            let records = try workspace.ports.conversations.records(dataRoot: dataRoot, locked: true)
                .filter { $0.agent.caseInsensitiveCompare("bot:" + id.uuidString) == .orderedSame }
            var askedIDs: Set<String> = []
            for record in records {
                let receipt = record.sendEvidence
                for value in [receipt["entry_id"], receipt["message_id"], record.readInput?["message_id"]] {
                    if case .string(let entry)? = value { askedIDs.insert(entry.uppercased()) }
                }
            }
            func asked(_ entry: ShelfEntry) -> Bool {
                entry.asked == true || askedIDs.contains(entry.id.uuidString)
            }
            let marks: [ShelfRunHealth: String] = [.ok: "✓", .nothingNew: "○", .partial: "~", .failed: "✗"]
            func rows(_ list: [ShelfEntry], _ mark: (ShelfEntry) -> String, more: String) -> [String] {
                list.prefix(4).map { pad(age(now.timeIntervalSince($0.runAt)), 7) + pad(mark($0), 3)
                    + clip(($0.briefVersion == bot.briefVersion ? "" : "(earlier brief) ") + sentence($0.headline), 78) }
                    + (list.count > 4 ? ["+\(list.count - 4) \(more)"] : [])
            }
            let runs = entries.filter { !asked($0) }, talk = entries.filter(asked)
            return screen([bot.name.uppercased(), "helper", state] + (state.contains(cadence) ? [] : [cadence]),
                [section("ABOUT", [clip(firstLine(bot.brief), 90)] + (standing.line.map { [$0] } ?? [])),
                 section("RUNS", runs.isEmpty ? ["no runs yet"] : rows(runs, { marks[$0.runHealth] ?? "·" }, more: "earlier runs · item \"replies\"")),
                 section("TALK", rows(talk, { _ in "↩" }, more: "earlier replies"))],
                verbs: [(slug + ".say", "sends a message now (text)"), (slug + ".run", "run it once now"), ("app {action:\"bot.update\", args:{id:\"\(id)\", fields:{…}}}", "change how it works")]
                    + (bot.canPause ? [bot.paused ? (slug + ".resume", "resume automatic runs") : (slug + ".pause",
                        "pause automatic runs")] : []))
        } catch { return nameFailure(error) }
    }


    static func personRoom(workspace: WorkspaceOperation, _ agent: String, label: String?, dataRoot: URL, person: String, scope: String,
        now: Date,
                                   observed: ((AgentWorld, Date, Set<String>) -> Void)?) async -> String? {
        do {
            let world = await readWorld(workspace: workspace, dataRoot, now: now)
            if let failure = world.sourceFailure("people", "contacts") { return screen([agent, "unavailable"], [[failure]], verbs: []) }
            let (records, chats) = (world.records, world.chats)
            let everyone = world.routes
            let contact = everyone.first { $0.id.caseInsensitiveCompare(agent) == .orderedSame }
                ?? Contact(id: agent, name: records.first { $0.agent == agent }?.name ?? agent, kind: nil)
            let record = try workspace.ports.conversations.find(dataRoot: dataRoot, scopeSessionID: scope, agent: agent, label: label)
            let identity = world.identity
            let members = Set(identity.members(contact.id))
            let theirs = chats.filter { members.contains($0.who) }
            let bare = Contact(id: contact.id, name: contact.name, kind: nil)
            let healthID = world.healthID(for: contact, record: record), health = world.health[healthID]
            let state = state(bare, record: record, chat: theirs.first { $0.id != scope }, answered: world.answered, now: now, dataRoot: dataRoot,
                health: health).text
            let slug = try withNames(workspace: workspace, dataRoot) { $0.slug(id: contact.id, name: contact.name) }

            let owner = contact.id.hasPrefix("peer:") ? String(contact.id.dropFirst(5)) : contact.id
            let thread: [ContactThread.Line]
            do { thread = try ContactThread.mergedTranscript(dataRoot: dataRoot, owner: owner, tailBytes: 65_536, identity: identity).lines }
            catch {
                let repair = """
                    Tell the user: contact \(owner)'s transcript store could not be read: \(error.localizedDescription). Restore access at the named paths, \
                    preserving every conversation.
                    """
                return screen([contact.name, "History unavailable"], [[readFailure(error, reason: "contact_history_unavailable",
                    remedy: Repair.remedy(owner: "Contact history for " + owner, nextCall: nil, tap: repair, instruction: repair))]], verbs: [])
            }
            var labels = Dictionary(everyone.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            for member in members { labels[member] = slug }
            let shown = ContactThread.project(thread.suffix(6), person: person, own: "me", names: labels)
            var talk = shown.map {
                line($0.date, $0.speaker + ($0.door.map { " · " + $0 } ?? ""), $0.text, now: now)
            }
            var answers: [String: String] = [:]
            for row in thread.suffix(6) where !row.mine { if let id = row.answers { answers[id] = said(row.text) } }
            if let chat = theirs.first(where: { $0.id != scope }),
               chat.at > max(thread.last?.at ?? .distantPast, record?.exchanges?.last?.sentAt ?? .distantPast) {
                let tail = try chatTail(chat.id, dataRoot: dataRoot).suffix(6)
                let projected = ContactThread.project(tail, person: person, own: "me",
                    names: identity.doors, contactPrefix: slug + " · ")
                talk = projected.map { line($0.date, $0.speaker, $0.text, now: now) }
                answers = [:]
                for older in theirs.filter({ $0.id != scope && $0.id != chat.id }).prefix(3) {
                    if let last = try chatTail(older.id, dataRoot: dataRoot, bytes: 16_384).last(where: { !$0.mine }) {
                        let projected = ContactThread.project([last], person: person,
                            names: identity.doors, contactPrefix: slug + " · ")[0]
                        talk.insert(line(last.date, projected.speaker, "session " + older.id + " · " + last.text, now: now), at: 0)
                    }
                }
            }
            if talk.isEmpty, contact.kind == "routine" {
                let replies = try await ContactThread.project(routineReplies(workspace: workspace, dataRoot: dataRoot).suffix(6), names: labels,
                    unattested: contact.name)
                talk = replies.map { line($0.date, $0.speaker, $0.text, now: now) }
            }
            if talk.isEmpty, let record, record.retainedReply != nil {
                let replyLine = try ContactThread.project(ContactThread.mergedLines(dataRoot: dataRoot, owner: owner, identity: identity),
                    names: labels, answering: record.operationID)
                if let reply = replyLine.first {
                    talk.append(line(reply.date, reply.speaker, reply.text, now: now))
                } else {
                    talk.append("A reply record exists, but its matching conversation line is unavailable; history is incomplete.")
                }
            }
            let latestJob = label == nil ? world.work.filter { $0.scope == scope && members.contains($0.agent) && $0.message != nil }
                .max { $0.at < $1.at } : nil
            if let job = latestJob, let word = job.message, job.at >= (record?.exchanges?.last?.sentAt ?? .distantPast) {
                talk = Array(talk.suffix(5)) + [line(job.at, "me · " + word, job.id, now: now)]
            } else if let record, let sent = AgentMessageStanding.current(record, contact: contact.name, root: dataRoot) {
                talk = Array(talk.suffix(5)) + [sent.datedWord]
            }
            if talk.isEmpty { talk = ["no messages yet"] }
            var outcome: [String] = []
            if let problem = health?.problem { outcome.append(problem) }
            if let record, record.sendFailed || health?.resolves(record) != true && record.phase == "attention" {
                let receipt = AgentConversationRecord.sendEvidence(record.sendReceipt)
                let peer = contact.id.hasPrefix("peer:") ? (try? workspace.ports.conversations.peers(dataRoot: dataRoot))?.first { "peer:" + $0
                    .id == contact.id } : nil
                outcome.append(sendFailure(bare, receipt: receipt) ?? failureFace(.object(receipt)))
                if peer?.canAnswerBack == false { outcome.append(
                    "Replies from \(contact.name) aren't connected: one comes only as an ordinary message, if it comes.") }
                outcome.append(AgentConversationSession.unsettledAttention(record)
                    ? slug + ".say queues behind it until settlement or cancellation: app {action:\"agent.cancel\",args:{agent:\"\(contact.id)\"}}."
                    : slug + ".say sends a new message here; it never repeats the earlier one.")
            }

            let listed = Array(theirs.filter { !$0.id.hasPrefix("bench-") }.prefix(3))
            let chatLines = try withNames(workspace: workspace, dataRoot) { book in
                try listed.map { chat -> String in
                    if chat.id == scope { return pad("this chat", 10) + age(now.timeIntervalSince(chat.at)) }
                    return pad("chat.\(try book.number("chat", id: chat.id) { Set(chats.map(\.id)) })", 10)
                        + clip(chat.title, 50) + " · " + age(now.timeIntervalSince(chat.at))
                }
            } + (theirs.count > listed.count ? ["+\(theirs.count - listed.count) more · item \"conversations\""] : [])
            var verbs = [(slug + ".say", "sends a message now; queues behind a pending reply (text)")]
            if let writer = try? AgentConversationView.worklog(dataRoot: dataRoot)?.writer, members.contains("peer:" + writer.id) {
                verbs.append(("app {action:\"claude.worklog\"}", "recent recorded work, newest first; separate from chat replies"))
            }
            if listed.contains(where: { $0.id != scope }) { verbs.append(("chat.N", "open one of those chats")) }
            let kind = contact.kind ?? "agent"
            observed?(world, now, [healthID])
            if !workspace.previewing, contact.kind == "routine", !answers.isEmpty {
                do { try workspace.ports.conversations.shown(answers: answers, peer: contact.id, scope: scope, dataRoot: dataRoot) }
                catch {
                    let repair = """
                        Contact \(owner)'s reply handover evidence could not be read: \(error.localizedDescription). Repair the named contact or \
                        agents/grok-requests file while preserving its contents.
                        """
                    return screen([contact.name, "Reply handover unavailable"], [[readFailure(error, reason: "contact_request_unavailable",
                        remedy: Repair.remedy(owner: "Contact reply handover for " + owner, nextCall: nil, tap: repair, instruction: repair))]], verbs: [])
                }
            }
            return freshness(world) + "\n" + screen([contact.name.uppercased(), kind, state],
                [section("TALK", talk), section("LAST SEND", outcome), section("CONVERSATIONS", chatLines)],
                    verbs: verbs)
        } catch { return nameFailure(error) }
    }


    static func chatRoom(workspace: WorkspaceOperation, _ id: String, title: String, dataRoot: URL, person: String, scope: String, issue: String?,
        value: JSONValue?,
        now: Date) async -> String? {
        do {
            if let issue {
                return screen([clip(title, 40), "unavailable"], [section("READ", [issue])],
                              verbs: [("conversations", "every chat, both directions")])
            }
            guard case .object(let result)? = value, result["session_id"] == .string(id),
                  case .array(let messages)? = result["messages"] else { return nil }
            let world = await readWorld(workspace: workspace, dataRoot, now: now)
            if let failure = world.sourceFailure("people", "contacts") { return screen(["CONVERSATION", "unavailable"], [[failure]], verbs: []) }
            let chat = world.chats.first { $0.id == id }
            let who = try withNames(workspace: workspace, dataRoot) { book in
                chat.flatMap { chat in world.contacts.first { $0.id == chat.who || $0.name.lowercased() == chat.who } }
                    .map { book.slug(id: $0.id, name: $0.name) }
            } ?? chat?.who ?? person
            var talk: [String]
            if id == scope {
                talk = ["this is the chat you are in"]
            } else {
                talk = messages.suffix(6).compactMap { message in
                    guard case .object(let row) = message, case .string(let text)? = row["text"] else { return nil }
                    let at = if case .string(let timestamp)? = row["timestamp"] { NativeTimestampFormat.parseISO8601FractionalFirst(timestamp) } else { Optional<Date>.none }
                    let speaker: String = if row["role"] == .string("assistant") { "me" }
                        else if case .string(let principal)? = row["agent_id"] { world.contacts.first { $0.id == principal }?.name ?? principal }
                        else { person }
                    return line(at, speaker, text, now: now)
                }
                if messages.isEmpty { talk = ["no messages yet"] }
            }
            let header = [clip(chat?.title ?? title, 40), who] + (chat.map { [age(now.timeIntervalSince($0.at))] } ?? [])
            return freshness(world) + "\n" + screen(header, [section("TALK", talk)],
                verbs: (who == person ? [] : [(who + ".say", "sends them a message now (text)")]) + [("conversations", "every chat, both directions")])
        } catch { return nameFailure(error) }
    }

    static func chatTail(_ id: String, dataRoot: URL, bytes: UInt64 = 98_304) throws -> [LogLine] {
        guard NativeAgentChatSessionID.normalizedPathComponent(id) != nil else { throw CocoaError(.fileReadInvalidFileName) }
        let url = DataRootPaths.liveTranscript(id, in: dataRoot)
        var size = bytes, tail = try logTail(url, bytes: size)
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return tail }
        guard let file = attributes[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
        while !tail.contains(where: { !$0.mine }), size < 2_097_152, file.uint64Value > size {
            size = min(size * 4, 2_097_152)
            tail = try logTail(url, bytes: size)
        }
        return tail
    }

    package typealias LogLine = ContactThread.Line

    static func logTail(_ url: URL, bytes: UInt64) throws -> [LogLine] {
        let damaged = CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
        let rows = try StandingTranscripts.lines(StandingTranscripts.session(url), at: url, newest: Int(bytes)).compactMap { line -> ContactThread.Line? in
            guard line.closed else { return nil }
            switch line.fault?.kind {
            case .unreadable, .blank, .malformed, .loose: throw damaged
            case nil, .empty, .misshapen: break
            }
            guard let row = line.row, row.role == "user" || row.role == "assistant" else { return nil }
            guard row.row.id != nil, row.row.hasWords, row.row.line.date != nil, row.row.line.provenanceFailure == nil else { throw damaged }
            return ContactThread.Line(try row.opened())
        }
        return ContactThread.project(rows, style: .log)
    }

    package static func routineReplies(workspace: WorkspaceOperation, dataRoot: URL) async throws -> [LogLine] {
        let requests = try workspace.ports.conversations.answeredRequests(dataRoot: dataRoot)
            .compactMap { request -> (run: String, chat: String)? in
                guard let run = request.run, let chat = request.chat, NativeAgentChatSessionID.normalizedPathComponent(chat) != nil else { return nil }
                return (run, chat)
            }.prefix(5)
        let chats = Array(Set(requests.map { $0.chat })).sorted()
        let files = chats.map { DataRootPaths.liveTranscript($0, in: dataRoot) }
        let runs = Set(requests.map { $0.run.uppercased() })
        return try AgentMemo.shared.cached(dataRoot.standardizedFileURL.path + "\u{0}routine",
                stamp: requests.flatMap { [$0.run, $0.chat] } + files.map(stamp)) {
            var seen: Set<String> = []
            return try files.flatMap { try logTail($0, bytes: 262_144) }
                .filter { !$0.mine && $0.run.map { runs.contains($0.uppercased()) } == true && seen.insert($0.text).inserted }
                .sorted { $0.at < $1.at }
        }
    }

    static func helpersRoom(workspace: WorkspaceOperation, dataRoot: URL, person: String, now: Date) async -> String {
        do {
            let world = await readWorld(workspace: workspace, dataRoot, now: now)
            if let failure = world.sourceFailure("bots", "running helpers") { return screen(["HELPERS", "unavailable"], [[failure]], verbs: []) }
            let botsState=world.unread.contains("bots") ? "unavailable" : world.pending.contains("bots") ? "stale" : "available"
            let runningState=world.unread.contains("running helpers") ? "unavailable" : world.pending.contains("running helpers") ? "stale" : "available"
            if botsState == "unavailable" {
                return freshness(world)+"\n"+screen(["HELPERS","unavailable"],[["Helper definitions and shelf source unavailable."]],verbs:[])
            }
            var bindings: [String:(name:String,state:String)] = [:]
            let facts: [JSONValue] = try withNames(workspace: workspace, dataRoot) { book in
                world.bots.map { bot in
                    let standing=world.standings[bot.id], entry=standing?.told, ran=entry ?? standing?.newest, running=world.running.contains(bot.id)
                    var state="idle"
                    if runningState == "unavailable" { state="run status unavailable" }
                    else if running { state="⟳ running" }
                    else if let entry {
                        switch entry.runtimeStatus {
                        case .completed:
                            state = switch entry.runHealth {
                            case .ok: "✓ ok"
                            case .nothingNew: "○ nothing new"
                            case .partial: "~ partial"
                            case .failed: "✗ failed"
                            }
                        case .failed: state="✗ failed"
                        case .stopped: state="✗ stopped"
                        case .interrupted: state="✗ interrupted"
                        case .waitingForApproval: state="waiting approval"
                        case .waitingOnPerson: state="waiting on "+person
                        }
                    }
                    else if ran != nil { state="not run since its brief changed" }
                    if bot.paused { state += " · paused" }
                    let key=bot.id.uuidString
                    bindings[key]=(book.slug(id:"bot:"+key,name:bot.name),state)
                    return .object(["key":.string(key),"running":runningState == "unavailable" ? .null : .bool(running),"paused":.bool(bot.paused),
                        "runAt":ran.map { .double($0.runAt.timeIntervalSince1970) } ?? .null,
                        "age":ran.map { .string(age(now.timeIntervalSince($0.runAt))) } ?? .null,
                        "cadence":.string(clip(bot.scheduleWords,40))])
                }
            }
            do {
                let result=await workspace.ports.tools.readoutFace(.object(["mode":.string("helpersRoom"),"rows":.array(facts),
                    "sources":.object(["bots":.string(botsState),"running":.string(runningState)])]),dataRoot:dataRoot)
                let face: PartFace
                switch result {
                case .success(let value): face=value
                case .failure(let error): throw error
                }
                let rows=try face.sections.filter { $0.id.hasPrefix("helpers:") }.flatMap(\.rows).map { row -> (name:String,text:String) in
                    if let bound=bindings[row.id] { return (bound.name,clip(row.title,max(0,87-bound.state.count))+" · "+bound.state) }
                    throw AgentWorkspaceFailure(message:"Helper face named an unbound helper.")
                }
                let targets=["open":"<name>","run":"<name>.run","say":"<name>.say","settings":#"app {action:"bot.update", args:{id,fields:{…}}}"#]
                let verbs=try (face.sections.first { $0.id == "verbs" }?.rows ?? []).map { verb -> (String,String) in
                    if let target=targets[verb.id] { return (target,verb.title) }
                    throw AgentWorkspaceFailure(message:"Helper face named an unbound action.")
                }
                let width=min(20,(rows.map(\.name.count).max() ?? 0)+2)
                let availability=runningState == "unavailable" ? "\nRunning helper source unavailable." : ""
                let header=face.sections.first { $0.id == "header" }?.rows.map(\.title) ?? []
                let empty=face.sections.first { $0.id == "empty" }?.rows.map(\.title) ?? []
                return freshness(world)+availability+"\n"+screen(header,
                    [rows.isEmpty ? empty : rows.map { pad(clip($0.name,30),width)+$0.text }],verbs:verbs)
            } catch {
                return freshness(world)+"\n"+screen(["HELPERS","unavailable"],[[error.localizedDescription]],verbs:[])
            }
        } catch { return nameFailure(error) }
    }


    static func peopleRoom(workspace: WorkspaceOperation, dataRoot: URL, scope: String, now: Date, observed: ((AgentWorld, Date,
        Set<String>) -> Void)?) async -> String {
        let world = await readWorld(workspace: workspace, dataRoot, now: now)
        if let failure = world.sourceFailure("people", "contacts") { return screen(["PEOPLE", "unavailable"], [[failure]], verbs: []) }
        let (cells, needs, _, health) = peopleRows(workspace: workspace, world, dataRoot: dataRoot, now: now, scope: scope, limit: .max)
        let width = min(20, (cells.map(\.name.count).max() ?? 0) + 2)
        observed?(world, now, health)
        return freshness(world) + "\n" + screen(["PEOPLE", "\(cells.count) contact\(cells.count == 1 ? "" : "s")"] + (needs.isEmpty ? []
            : ["\(needs.count) ask for input"]),
            [cells.isEmpty ? ["no one yet · item \"connections\" adds someone"] : cells.map { pad(clip($0.name, 30), width) + clip($0.state, 80) }],
            verbs: [("<name>", "open their conversation"), ("<name>.say", "sends a message now; queues behind a pending reply (text)"), ("conversations",
                "every chat, both directions")])
    }


    static func conversationsRoom(workspace: WorkspaceOperation, dataRoot: URL, person: String, scope: String, now: Date,
        page: Int = 0) async -> String {
        do {
            let world = await readWorld(workspace: workspace, dataRoot, now: now)
            if let failure = world.sourceFailure("people", "contacts") { return screen(["CONVERSATIONS", "unavailable"], [[failure]], verbs: []) }
            func who(_ record: AgentConversationRecord) -> String {
                let agent = record.agent
                if agent.lowercased().hasPrefix("bot:"), let id = UUID(uuidString: String(agent.dropFirst(4))) { return "bot:" + id.uuidString }
                let identity = world.identity.canonical(agent)
                return world.contacts.first { world.identity.canonical($0.id) == identity }?.id ?? agent
            }
            var order: [String] = [], groups: [String: [AgentConversationRecord]] = [:]
            for record in world.records.sorted(by: { $0.updatedAt > $1.updatedAt }) {
                let id = who(record)
                if groups[id] == nil { order.append(id) }
                groups[id, default: []].append(record)
            }
            let shown = Array(order.dropFirst(page * 12).prefix(12))
            var named: [String: AgentWorkspaceAction] = [:]
            let rows: [(String, String)] = try withNames(workspace: workspace, dataRoot) { book in
                shown.compactMap { id in
                    guard let records = groups[id], let record = records.first else { return nil }
                    let slug = book.slug(id: id, name: record.name)
                    var state: String
                    if id.hasPrefix("bot:"), let uuid = UUID(uuidString: String(id.dropFirst(4))), let bot = world.bots.first(where: { $0.id == uuid }) {
                        state = helperState(bot, standing: world.standings[uuid], running: world.running.contains(uuid), person: person, now: now)
                    } else if id.hasPrefix("peer:"), !world.contacts.contains(where: { $0.id == id || $0.agents.contains(id) }) {
                        state = "disconnected · last send " + age(now.timeIntervalSince(record.exchanges?.last?.sentAt ?? record.operationStartedAt ?? record
                            .updatedAt)) + " ago"
                    } else {
                        let contact = Contact(id: id, name: record.name, kind: nil)
                        let chat = world.chats.first { $0.id != scope && world.identity.canonical($0.who) == world.identity.canonical(id) }
                        state = AgentScreen.state(contact, record: record, chat: chat, answered: world.answered, now: now, dataRoot: dataRoot).text
                    }
                    return (slug, clip(record.name, 30) + " · " + state)
                }
            }
            if page > 0 { named["conversations.previous"] = .open(.conversations(page: page - 1)) }
            if order.count > (page + 1) * 12 { named["conversations.more"] = .open(.conversations(page: page + 1)) }
            if !workspace.previewing { AgentNamed.shared.keep(dataRoot, named, room: "conversations", scope: scope) }
            let width = min(20, (rows.map(\.0.count).max() ?? 0) + 2)
            var verbs = [("<name>", "open the conversation"), ("<name>.say", "sends a message now; queues behind a pending reply (text)")]
            if order.count > (page + 1) * 12 { verbs.append(("conversations.more", "the next \(min(12, order.count - (page + 1) * 12)) older")) }
            if page > 0 { verbs.append(("conversations.previous", "newer ones")) }
            verbs.append(("people", "everyone I can reach"))
            return freshness(world) + "\n" + screen(["CONVERSATIONS", "\(order.count)"] + (order.count > 12
                ? ["\(page * 12 + 1)–\(page * 12 + shown.count) shown"] : []),
                [rows.isEmpty ? ["none yet"] : rows.map { pad(clip($0.0, 30), width) + $0.1 }], verbs: verbs)
        } catch { return nameFailure(error) }
    }
}
