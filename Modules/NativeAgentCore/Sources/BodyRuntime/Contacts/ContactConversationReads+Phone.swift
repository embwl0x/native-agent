import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ContactConversationReads+Phone.swift` | The phone's agents list from each contact's newest messages, the newest page of one contact's thread read alone |

extension AgentContactPresentation {
    func newest(in lines: [AgentContactThreadLine], flight: AgentContactFlight?, waiting: Bool) -> AgentMessageStanding? {
        if let queued = flight?.queued.last { return queued.standing(contact: name) }
        if waiting, let awaited = lines.last(where: { $0.standing?.awaited == true })?.standing { return awaited }
        return lines.last?.standing
    }

    func headline(in lines: [AgentContactThreadLine], flight: AgentContactFlight?, waiting: Bool, unread: String?) -> String {
        if unread != nil { return "I can’t read our conversation" }
        if let standing = newest(in: lines, flight: flight, waiting: waiting) { return standing.word }
        guard let last = lines.last else { return lastActivityAt == nil ? "No exchanges recorded" : "Last active" }
        if last.fromAgent { return last.byPerson ? "You wrote last" : "I wrote last" }
        return last.answers == nil ? "\(name) wrote last" : "Answered"
    }

    var connection: String? {
        if let problem = health?.problem { return problem }
        if !owedExperiences.isEmpty {
            return owedExperiences.count == 1 ? "1 of my messages is unanswered" : "\(owedExperiences.count) of my messages are unanswered"
        }
        return health?.word
    }
}

extension AgentContactThreads {
    private static let phoneLines = 32
    private static let phoneText = 2_000

    static func mobileAgents(root: URL, contacts: ContactListFacade) async throws -> [MobileAgentRow] {
        while true {
            let begun = ContactReadings.begin(root)
            let snapshot = try await read(root: root, contacts: contacts, refreshDoors: false, extent: .newest)
            let rows = snapshot.contacts.map { mobileRow($0, in: snapshot, begun: begun, root: root) }
            if rows.allSatisfy({ $0.revision != nil }) { return rows }
            try Task.checkCancellation()
        }
    }

    static func mobileThread(_ id: String, root: URL, contacts: ContactListFacade) async throws -> MobileAgentThread? {
        while true {
            let begun = ContactReadings.begin(root)
            let snapshot = try await read(root: root, contacts: contacts, refreshDoors: false, extent: .one(id))
            guard let contact = snapshot.contacts.first(where: { $0.id == id }) else { return nil }
            let row = mobileRow(contact, in: snapshot, begun: begun, root: root)
            guard row.revision != nil else { try Task.checkCancellation(); continue }
            let lines = snapshot.lines[id] ?? [], queued = snapshot.flights[id]?.queued ?? []
            let tail = lines.suffix(phoneLines)
            var truncated = lines.count > tail.count || id.hasPrefix("peer:") && snapshot.reach[id] != .whole
            func excerpt(_ text: String) -> String {
                let part = text.prefix(phoneText)
                if part.endIndex != text.endIndex { truncated = true }
                return String(part)
            }
            var shownLines = tail.map { line in
                var shown = MobileAgentLine(id: line.id, speaker: line.byPerson ? "You" : line.fromAgent ? "Agent" : contact.name,
                                            text: excerpt(line.text), at: line.at?.timeIntervalSince1970 ?? 0)
                shown.standing = line.standing?.shown
                return shown
            }
            let written = Set(lines.compactMap(\.sendID))
            shownLines += queued.filter { !written.contains($0.id) }.map { item in
                var shown = MobileAgentLine(id: item.message ?? item.id, speaker: item.byPerson ? "You" : "Agent", text: excerpt(item.text),
                                            at: item.at.timeIntervalSince1970)
                shown.standing = item.standing(contact: contact.name).shown
                return shown
            }
            return MobileAgentThread(agent: row, lines: shownLines, truncated: truncated)
        }
    }

    private static func mobileRow(_ contact: AgentContactPresentation, in snapshot: Snapshot, begun: Int64, root: URL) -> MobileAgentRow {
        let id = contact.id, lines = snapshot.lines[id] ?? [], last = lines.last
        var row = MobileAgentRow(id: id, name: contact.name, via: contact.via, lastExchange: String((last?.text ?? "").prefix(240)),
                                 status: contact.connection ?? "", sendRestriction: contact.sendRestriction)
        row.experiences = contact.owedExperiences.map(\.mobile)
        row.lastActivityAt = [contact.lastActivityAt, last?.at].compactMap { $0 }.max()?.timeIntervalSince1970
        row.unread = snapshot.unread[id]
        row.stateLine = contact.headline(in: lines, flight: snapshot.flights[id], waiting: snapshot.waiting.contains(id), unread: row.unread)
        guard var source = snapshot.sources[id] else { return row }
        source.row = row
        row.revision = ContactReadings.settle(id, source, begun: begun, root: root)
        return row
    }
}
