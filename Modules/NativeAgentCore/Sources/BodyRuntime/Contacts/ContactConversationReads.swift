import AppKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Darwin
// Blueprint: | `ContactConversationReads.swift` | Contact history read one contact at a time, one unbroken page of the newest for a contact whose thread is looked at, all of it once that thread is read further back, and the last of it for the others, a contact whose sources are as they were keeping the lines already read, each message with its standing and one line for a message the user sent again; a conversation that cannot be read makes only its own contact say so; live flights |

public struct AgentContactPresentation: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let via: String
    public var sendRestriction: String? = nil
    public var needsYou = false
    public var lastActivityAt: Date? = nil
    public var appBundleID: String? = nil
    public var link: Link? = nil
    public var dot = false
    public var health: AgentLocalHealth? = nil
    public var owedExperiences: [Experience] = []
    public var initial: String { name.first.map { String($0).uppercased() } ?? "?" }

    public enum Link: Equatable, Sendable {
        case desktopApp, routine
        public var words: String { self == .desktopApp ? "Desktop app" : "Routine" }
    }
}

public struct AgentContactThreadLine: Identifiable, Equatable, Sendable {
    public let id: String
    public let fromAgent: Bool
    public let text: String
    public let at: Date?
    public var byPerson = false
    public var door: String? = nil
    public var fetched = false
    public var resultID: UUID? = nil
    public var session: String? = nil
    public var views: [ShownView] = []
    public var sendID: String? = nil
    public var answers: String? = nil
    public var standing: AgentMessageStanding? = nil
    public var turn: String? = nil
}

public struct AgentContactFlight: Equatable, Sendable {
    public let recordID: String
    public let agent: String
    public let label: String
    public let scope: String
    public let inFlight: Bool
    public var live: AgentConversationLive?
    public var queued: [Queued]
    public var stop: AgentConversationStop?
    public let unsettled: Bool

    public struct Queued: Identifiable, Equatable, Sendable {
        public enum State: Equatable, Sendable { case queued, sending, held(String), notSent(String) }
        public let id: String
        public let text: String
        public let at: Date
        public let byPerson: Bool
        public let state: State
        public var waitingForMac = false
        public var message: String? = nil

        public func standing(contact: String) -> AgentMessageStanding {
            var standing = AgentMessageStanding(departure: .queued, heard: false, answer: .none, contact: contact)
            switch state {
            case .queued: if waitingForMac { standing.why = "It goes once the Mac is free." }
            case .sending: standing.departure = .going
            case .held(let reason): standing.why = reason
            case .notSent(let reason): standing.departure = .stayed; standing.why = reason
            }
            return standing
        }
    }

    public init?(_ record: AgentConversationRecord, live: AgentConversationLive?) {
        let queued = (record.queued ?? []).map { item in
            Queued(id: item.id, text: item.text, at: item.queuedAt, byPerson: item.byPerson == true,
                   state: item.notSentReason.map { .notSent($0) }
                       ?? item.held.map { .held($0) } ?? (item.id == record.queueReservation ? .sending : .queued),
                   waitingForMac: item.waitingForMac == true, message: item.personMessageID)
        }
        let stop = record.stop?.operationID == record.operationID ? record.stop : nil
        let inFlight = ["sending", "waiting"].contains(record.phase)
        guard live != nil || !queued.isEmpty || stop != nil else { return nil }
        (recordID, agent, label, scope) = (record.id, record.agent, record.label, record.scopeSessionID)
        (self.inFlight, self.live, self.queued, self.stop) = (inFlight, live, queued, stop)
        unsettled = AgentConversationSession.unsettledAttention(record)
    }

    public var working: Bool { inFlight && live?.state == "working" }
    public var partial: String? {
        guard working, live?.streams == true, let text = live?.partial?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return live?.partialTruncated == true ? "…" + text : text
    }
}

public enum AgentContactThreads {
    enum Reach: Int, Comparable, Sendable {
        case last, page, whole

        static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }
    }

    public enum Extent: Sendable {
        case newest, one(String)
        case looked([String: Bool])

        func takes(_ contact: String) -> Bool { if case .one(let id) = self { id == contact } else { true } }
        func reach(_ contact: String) -> Reach {
            switch self {
            case .newest: .last
            case .one(let id): id == contact ? .page : .last
            case .looked(let whole): whole[contact].map { $0 ? .whole : .page } ?? .last
            }
        }
    }

    static let pageLines = TranscriptsFacade.pageRows

    public struct Snapshot: Sendable {
        public var contacts: [AgentContactPresentation]
        public var lines: [String: [AgentContactThreadLine]]
        public var waiting: Set<String>
        public var unread: [String: String]
        public var ledgerIssue: String?
        public var flights: [String: AgentContactFlight]
        public var flightRecords: [String: String] = [:]
        var reach: [String: Reach] = [:]
        var standing: Standing?
        var sources: [String: ContactReadingSource] = [:]
        public init(contacts: [AgentContactPresentation], lines: [String: [AgentContactThreadLine]],
                    waiting: Set<String>, unread: [String: String], ledgerIssue: String? = nil,
                    flights: [String: AgentContactFlight],
                    flightRecords: [String: String] = [:]) {
            (self.contacts, self.lines, self.waiting, self.unread, self.flights) = (contacts, lines, waiting, unread, flights)
            (self.ledgerIssue, self.flightRecords) = (ledgerIssue, flightRecords)
        }
    }

    struct Standing: Equatable, Sendable {
        let records: SnapshotTailOpLog.FileStamp
        let talks: [String: SnapshotTailOpLog.FileStamp]
    }

    public struct Delta: Sendable {
        public var contacts: [AgentContactPresentation]?
        public var lines: [String: [AgentContactThreadLine]]?
        public var waiting: Set<String>?
        public var unread: (contacts: [String: String], ledger: String?)?
        public var flights: [String: AgentContactFlight]?
    }

    public static func changes(from old: Snapshot, to new: Snapshot) -> Delta? {
        let delta = Delta(contacts: old.contacts == new.contacts ? nil : new.contacts,
                          lines: old.lines == new.lines ? nil : new.lines,
                          waiting: old.waiting == new.waiting ? nil : new.waiting,
                          unread: old.unread == new.unread && old.ledgerIssue == new.ledgerIssue ? nil : (contacts: new.unread, ledger: new.ledgerIssue),
                          flights: old.flights == new.flights ? nil : new.flights)
        let unchanged = delta.contacts == nil && delta.lines == nil && delta.waiting == nil
            && delta.unread == nil && delta.flights == nil
        return unchanged ? nil : delta
    }

    private static func stamp(_ path: String) throws -> SnapshotTailOpLog.FileStamp {
        var info = stat()
        guard unsafe lstat(path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return .absent }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
        }
        return SnapshotTailOpLog.FileStamp(info)
    }

    public static func key(_ helper: UUID) -> String { "bot:" + helper.uuidString }

    private static func appBundleID(_ row: AgentContactRow, recipes: AgentRecipeStore.Snapshot) -> String? {
        if row.contact?.transport == .grokBot {
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: GrokBotRoute.bundleID) == nil
                ? nil : GrokBotRoute.bundleID
        }
        let host = row.contact.flatMap { AgentPeerStore.hostRowID($0.endpoint, recipes: recipes) } ?? row.id
        let bundle = row.contact.flatMap { AgentPeerStore.desktopBundleID($0.endpoint) }
            ?? recipes.hostsByID[host]?.bundleIDs.first
        return bundle.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) == nil ? nil : $0 }
    }

    public static func read(root: URL, contacts contactOwner: ContactListFacade,
                            refreshDoors: Bool = true, extent: Extent, last: Snapshot? = nil) async throws -> Snapshot {
        let standing = try standing(root: root)
        let doors: [AgentContactRow]
        let recordRead: Result<[AgentConversationRecord], Error>
        if !refreshDoors, await contactOwner.loaded, await contactOwner.loadError == nil {
            doors = await contactOwner.doors
            recordRead = Result { try AgentConversationStore(dataRoot: root).records() }
        } else {
            (doors, recordRead) = try await contactOwner.refreshDoors()
        }
        let dot = ChatGPTDotIPCTransport.snapshot(at: root)
        var contacts = presentations(doors, extent: extent, dot: dot)
        let identity = try AgentContactIdentity(dataRoot: root)
        let displayed = Dictionary(contacts.map { (identity.canonical($0.id), $0.id) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(contacts.map(\.id))
        let dots = Set(contacts.filter(\.dot).map(\.id))
        func owner(_ agent: String) -> String? {
            if ids.contains(agent) { return agent }
            if let id = displayed[identity.canonical(agent)] { return id }
            if agent.hasPrefix("bot:") { return UUID(uuidString: String(agent.dropFirst(4))).map(key) }
            return nil
        }

        var ledgerIssue: String?
        let records: [AgentConversationRecord]
        switch recordRead {
        case .success(let rows): records = rows
        case .failure(let error):
            try Task.checkCancellation()
            records = []
            ledgerIssue = "My record of what I sent couldn’t be read, so I can’t say what happened to those messages. Nothing in it was changed. "
                + NativeAgentSecretRedactor.redactText(error.localizedDescription)
        }
        let conversationIssue = ledgerIssue
        let earlier = identity.earlierTranscripts
        var jobs: [String: [AgentContactThreadLine]] = [:]
        do {
            for job in try AgentJobStore(dataRoot: root).jobs() where !job.isOwn {
                guard let id = owner(job.agent) ?? earlier[job.agent].flatMap(owner), extent.takes(id) else { continue }
                jobs[id, default: []] += job.contactMessages
            }
        } catch {
            try Task.checkCancellation()
            ledgerIssue = [ledgerIssue, "I couldn’t read the job receipts. " + NativeAgentSecretRedactor.redactText(error.localizedDescription)]
                .compactMap { $0 }.joined(separator: " ")
        }
        var latest: [String: AgentConversationRecord] = [:]
        var lastActive = Dictionary(contacts.compactMap { contact in
            contact.lastActivityAt.map { (contact.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        var grouped: [String: [AgentConversationRecord]] = [:]
        let live = AgentConversationLives(root: root)
        var activity: [String: AgentConversationLive] = [:]
        var atWork: Set<String> = []
        for record in records {
            guard let id = owner(record.agent), extent.takes(id) else {
                if let current = earlier[record.agent], let id = owner(current), extent.takes(id) {
                    grouped[id, default: []].append(record)
                }
                continue
            }
            grouped[id, default: []].append(record)
            if let current = live.current(for: record) {
                activity[record.id] = current
                if current.firstActivityAt != nil { atWork.insert(record.operationID) }
            }
            guard !dots.contains(id) else { continue }
            lastActive[id] = max(lastActive[id] ?? .distantPast, record.updatedAt)
            if record.updatedAt >= (latest[id]?.updatedAt ?? .distantPast) { latest[id] = record }
        }
        var lines: [String: [AgentContactThreadLine]] = [:]
        for (id, rows) in grouped where id.hasPrefix("bot:") { lines[id] = helperLines(rows, working: atWork) }
        let read = ContactTranscriptRead(root, doors: identity.doors)
        let archives = contacts.contains { extent.reach($0.id) > .last }
        var sources: [String: ContactReadingSource] = [:]
        var unread: [String: String] = [:], reached: [String: Reach] = [:]
        for contact in contacts {
            let wanted = extent.reach(contact.id)
            let stamps: Bool = if case .looked = extent { wanted > .last } else { false }
            let owners = identity.transcriptOwners(String(contact.id.dropFirst(5)))
            let entries = try read.entries(owners, archives: archives)
            let stamped = entries.compactMap { stamps || $0.hot ? $0.file : nil }
            let theirs = grouped[contact.id] ?? []
            let heldAnswers = Set(theirs.flatMap { row in
                (row.exchanges ?? []).filter { $0.heldAnswerID(in: row, root: root) != nil }.map(\.id)
            })
            let source = ContactReadingSource(name: contact.name, owners: owners, doors: identity.doors, dotAvailable: contact.dot ? dot.available : nil,
                transcripts: Dictionary(stamped.map { ($0.1.path, SnapshotTailOpLog.fileStamp($0.1)) }, uniquingKeysWith: { first, _ in first }),
                fetched: try? read.fetched(stamped),
                records: theirs, issue: ledgerIssue, working: atWork.intersection(theirs.map(\.operationID)), heldAnswers: heldAnswers,
                jobs: jobs[contact.id] ?? [])
            sources[contact.id] = source
            if let last, last.unread[contact.id] == nil, last.sources[contact.id] == source, let had = last.reach[contact.id], had >= wanted {
                lines[contact.id] = last.lines[contact.id]
                reached[contact.id] = had
                continue
            }
            reached[contact.id] = wanted
            do {
                let sends = ContactSends(ledger: AgentMessageStanding.ledger(theirs), issue: conversationIssue, working: atWork, dotAvailable: dot.available)
                let files = wanted == .last || stamps ? stamped : entries.map(\.file)
                let said = try contactLines(contact, read: read, owners: owners, transcripts: files, to: wanted,
                                            reaching: out(theirs, heldAnswers: heldAnswers, working: atWork), sends: sends, heldAnswers: heldAnswers)
                var merged = said.lines
                if !source.jobs.isEmpty {
                    let first = said.lines.first?.at ?? .distantPast
                    let ordered = source.jobs.sorted { ($0.at ?? .distantPast) < ($1.at ?? .distantPast) }
                    let floor = said.reach == .last ? (ordered.last?.at ?? first) : first
                    let extras = ordered.filter { said.reach == .whole || ($0.at ?? .distantPast) >= floor || $0.standing?.awaited == true }
                    var next = 0
                    merged = []
                    for line in said.lines {
                        while next < extras.count, (extras[next].at ?? .distantPast) < (line.at ?? .distantPast) {
                            merged.append(extras[next])
                            next += 1
                        }
                        merged.append(line)
                    }
                    merged += extras.dropFirst(next)
                }
                if !merged.isEmpty { lines[contact.id] = merged }
                reached[contact.id] = said.reach
            } catch {
                try Task.checkCancellation()
                unread[contact.id] = "I can’t read my conversation with \(contact.name). "
                    + NativeAgentSecretRedactor.redactText(error.localizedDescription)
                    + " Nothing in it was changed. Ask me to repair that file and keep its lines."
            }
        }
        for key in lines.keys {
            if let at = lines[key]?.compactMap(\.at).max() { lastActive[key] = max(lastActive[key] ?? .distantPast, at) }
        }

        let experiences = try await ExperienceStore.at(root).projection()
        assignOpenExperiences(experiences, to: &contacts, identity: identity, displayed: displayed)
        var waiting: Set<String> = []
        var flights: [String: AgentContactFlight] = [:]
        for (id, record) in latest {
            flights[id] = AgentContactFlight(record, live: activity[record.id])
            let answered = lines[id]?.contains { $0.answers == record.operationID } == true
            if let standing = AgentMessageStanding.current(record, contact: record.name, root: root, answered: answered,
                                                         working: atWork.contains(record.operationID)) {
                if standing.awaited { waiting.insert(id) }
            } else if ["sending", "waiting"].contains(record.phase) { waiting.insert(id) }
        }
        for (id, lines) in jobs where lines.contains(where: { $0.standing?.awaited == true }) { waiting.insert(id) }
        for id in dots where lines[id]?.last?.standing?.awaited == true { waiting.insert(id) }
        let ordered = contacts.sorted { a, b in
            switch (lastActive[a.id], lastActive[b.id]) {
            case let (x?, y?): x > y
            case (_?, nil): true
            default: false
            }
        }
        var snapshot = Snapshot(contacts: ordered, lines: lines, waiting: waiting, unread: unread, ledgerIssue: ledgerIssue, flights: flights,
                         flightRecords: latest.mapValues(\.id))
        snapshot.reach = reached
        snapshot.standing = standing
        snapshot.sources = sources
        return snapshot
    }

    private static func presentations(_ doors: [AgentContactRow], extent: Extent, dot: ChatGPTDotIPCTransport.Snapshot) -> [AgentContactPresentation] {
        let recipes = AgentRecipeStore.snapshot()
        return doors.compactMap { row -> AgentContactPresentation? in
            guard row.primary, let contact = row.contact, extent.takes(row.id) else { return nil }
            let isDot = ChatGPTDotIPCTransport.owns(contact, recipes: recipes)
            let canStart = contact.canStartTurn(dotAvailable: dot.available, recipes: recipes)
            let needsApproval = contact.transport != .mcpHost && !canStart
            let restriction: String?
            if isDot && !dot.available { restriction = dot.detail }
            else if needsApproval { restriction = "Reconnect to approve its program before sending a message." }
            else if !canStart { restriction = "Replies only" }
            else if !row.credentialAvailable { restriction = "This connection is unavailable for sending." }
            else { restriction = contact.unavailableAt == nil ? nil : contact.unavailableStep ?? "This connection is unavailable for sending." }
            return AgentContactPresentation(id: row.id,
                                 name: row.name,
                                 via: isDot ? dot.detail : via(contact, canStart: canStart),
                                 sendRestriction: restriction,
                                 needsYou: needsApproval,
                                 lastActivityAt: [contact.provenInboundAt, contact.provenOutboundAt]
                                   .compactMap { $0.flatMap(NativeTimestampFormat.parseISO8601) }.max(),
                                 appBundleID: appBundleID(row, recipes: recipes),
                                 link: link(row),
                                 dot: isDot,
                                 health: row.health)
        }.sorted { $0.sendRestriction == nil && $1.sendRestriction != nil }
    }

    private static func assignOpenExperiences(_ experiences: [Experience], to contacts: inout [AgentContactPresentation],
                                              identity: AgentContactIdentity, displayed: [String: String]) {
        var owed: [String: [Experience]] = [:]
        for experience in experiences where experience.isOpen {
            var seen: Set<String> = []
            for address in experience.addressedTo where address.hasPrefix("agent:") {
                let agent = identity.canonical(String(address.dropFirst(6)))
                if displayed[agent] != nil, seen.insert(agent).inserted { owed[agent, default: []].append(experience) }
            }
        }
        for index in contacts.indices {
            let agent = identity.canonical(contacts[index].id)
            contacts[index].owedExperiences = owed[agent] ?? []
        }
    }

    static func standing(root: URL) throws -> Standing {
        let folder = root.appendingPathComponent("chat/messages", isDirectory: true)
        var talks: [String: SnapshotTailOpLog.FileStamp] = [:]
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasPrefix(ChatSessionRetention.contactPrefix) {
                talks[name] = try stamp(folder.appendingPathComponent(name).path)
            }
        } catch CocoaError.fileReadNoSuchFile {}
        return Standing(records: try stamp(root.appendingPathComponent(AgentConversationStore.relativePath).path), talks: talks)
    }

    public static func readFlights(root: URL, last: Snapshot) throws -> [String: AgentContactFlight]? {
        guard try standing(root: root) == last.standing else { return nil }
        let records = try AgentConversationStore(dataRoot: root).records()
        let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let live = AgentConversationLives(root: root)
        var flights: [String: AgentContactFlight] = [:]
        for (contact, id) in last.flightRecords {
            if let record = byID[id] { flights[contact] = AgentContactFlight(record, live: live.current(for: record)) }
        }
        let heard = { (flight: AgentContactFlight?) in flight?.live?.firstActivityAt != nil }
        guard last.flightRecords.keys.allSatisfy({ heard(flights[$0]) == heard(last.flights[$0]) }) else { return nil }
        return flights
    }

    private static func via(_ contact: AgentPeerContact, canStart: Bool) -> String {
        switch contact.transport {
        case .grokBot: return "Routine · replies come back here"
        case .acp: return "Runs on this Mac"
        case .a2a: return "Over the network (A2A)"
        case .nativeAgent: return "Another NativeAgent"
        case .desktop: return "Desktop app on this Mac"
        case .desktopChat: return "Desktop app · through its chat window"
        case .mcpHost:
            return canStart
                ? "Through its settings on this Mac (MCP)"
                : "Replies only · Through its settings on this Mac (MCP)"
        }
    }

    private static func link(_ row: AgentContactRow) -> AgentContactPresentation.Link? {
        switch row.contact?.transport {
        case .grokBot?: return .routine
        case .desktop?, .desktopChat?: return .desktopApp
        default: return nil
        }
    }

}
