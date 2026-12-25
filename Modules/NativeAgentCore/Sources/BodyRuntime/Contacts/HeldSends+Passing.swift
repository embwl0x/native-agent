import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `HeldSends+Passing.swift` | When a held question that reached its contact is passed over: the one it was asked of has ended for good or is no longer a contact, which is looked at first, or a message sent after it was answered and no piece of work waits on it |

extension HeldSends {
    func passOver() async {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        var rows: [AgentConversationRecord]?
        var contacts: Set<String>?, rosterRead = false
        var waited: Set<String>?
        var passed = false
        for name in names where name.hasSuffix(".jsonl") {
            let record = read(String(name.dropLast(6)))
            guard record.awaited, let sent = record.sent else { continue }
            do {
                if rows == nil { rows = try AgentConversationStore(dataRoot: dataRoot).records(reconcilingApprovals: false) }
                if !rosterRead {
                    contacts = try AgentPeerStore(dataRoot: dataRoot).listIfPresent().map { Set($0.map { "peer:" + $0.id }) }
                    rosterRead = true
                }
                guard let rows, let row = rows.first(where: { $0.id == sent.row && $0.agent == sent.contact }) else { continue }
                let gone = row.agent.hasPrefix("peer:") && contacts?.contains(row.agent) == false
                guard let why = try gone ? HeldSend.callerEnded : passing(record.id, sent, row: row, in: rows) else { continue }
                if why != HeldSend.callerEnded {
                    if waited == nil { waited = try await DeskWaitReading.waitedSends(dataRoot: dataRoot) }
                    guard waited?.contains(record.id) != true else { continue }
                }
                let wrote: Bool = try append(record.id) { now in
                    guard now.awaited, now.sent != nil else { return (nil, false) }
                    var line = HeldSend.Line("passed")
                    line.by = why
                    return (line, true)
                }
                guard wrote else { continue }
                passed = true
                await Self.settle(record.id, dataRoot: dataRoot)
            } catch { nativeLog("Held send %@ could not be checked for being passed over: %@", record.id, error.localizedDescription) }
        }
        if passed { AgentConversationRunning.shared.changed() }
    }

    private func passing(_ id: String, _ sent: HeldSend.Line, row: AgentConversationRecord, in rows: [AgentConversationRecord]) throws -> String? {
        let exchanges = row.exchanges ?? []
        let reachedAt = row.reachedAt(id)
        guard reachedAt != nil || row.acceptedHeldSend(id) || exchanges.last(where: { $0.id == id })?.reachedRecipient == true else { return nil }
        if row.agent.hasPrefix("peer:"), let conversation = sent.conversation,
           let caller = ContactCaller(conversation: conversation, peer: String(row.agent.dropFirst(5))),
           AgentConversationStore.takenName(conversation, agent: row.agent, in: rows) == nil, try !caller.isLive() {
            return HeldSend.callerEnded
        }
        guard let reachedAt else { return nil }
        return exchanges.first { $0.id != id && $0.sentAt > reachedAt && ($0.replied || read($0.id).answered != nil) }?.id
    }
}
