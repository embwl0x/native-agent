import Synchronization
import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
import SenseCore
// Blueprint: | `AgentConversationStore+Release.swift` | Project changed conversations and open sends, a send on record with nothing open left as it is, send what waited for the Mac once it is free, and let settled words go to the transcript |

extension AgentConversationStore {
    private static let pendingByRoot = Mutex([String: Bool]())

    static func restoreProjections(engine: NativeAgentEngine) {
        let dataRoot = engine.dataRoot
        let store = Self(dataRoot: dataRoot)
        do {
            try store.locked { rows, committed in
                try store.stopOtherLives(&rows)
                try store.save(rows, committed: committed)
                store.recordExperiences(rows, revision: SnapshotTailOpLog.fileStamp(store.fileURL))
                let gone = try store.gone().filter { row in !rows.contains { $0.id == row.id } }
                if !gone.isEmpty { store.recordExperiences(gone, dropped: true) }
            }
        } catch { ExperienceStore.record(dataRoot, "agent-conversations") { _ in throw error } }
        release(dataRoot: dataRoot)
        HeldSends.publish(dataRoot: dataRoot, write: engine.writeContactEntry)
    }

    static func release(dataRoot: URL) {
        let root = dataRoot.standardizedFileURL.resolvingSymlinksInPath().path
        guard pendingByRoot.withLock({ pending -> Bool in
            if pending[root] != nil { pending[root] = true; return false }
            pending[root] = false
            return true
        }) else { return }
        Task.detached {
            repeat { await drain(dataRoot: dataRoot) }
            while pendingByRoot.withLock { pending -> Bool in
                if pending[root] == true { pending[root] = false; return true }
                pending[root] = nil
                return false
            }
        }
    }

    private static func drain(dataRoot: URL) async {
        let store = AgentConversationStore(dataRoot: dataRoot)
        if !MacPersonInput.presence().here,
           let waiting = try? store.recordsUnlocked(),
           waiting.contains(where: { $0.queued?.contains(where: { $0.waitingForMac == true }) == true }) {
            do {
                let driver = try await MacAttentionSessionStore.shared.bindDriver()
                var operation = MacOperationContext(dataRoot: dataRoot)
                operation.driver = driver
                let mac = operation
                if driver.allowsEmission(context: mac) {
                    do {
                        try store.locked { rows, committed in
                            guard driver.allowsEmission(context: mac), !MacPersonInput.presence().here else { return }
                            var changed = false
                            for i in rows.indices {
                                for j in rows[i].queued?.indices ?? 0..<0 where rows[i].queued?[j].waitingForMac == true {
                                    rows[i].queued?[j].waitingForMac = nil
                                    rows[i].queued?[j].held = nil
                                    changed = true
                                }
                            }
                            if changed { try store.save(rows, committed: committed) }
                        }
                    } catch { nativeLog("AgentConversationStore: waiting Mac sends stay queued: %@", error.localizedDescription) }
                }
            } catch {
                nativeLog("AgentConversationStore: waiting sends remain queued; driver authority unavailable: %@", error.localizedDescription)
            }
        }
        await store.nameWords()
    }

    struct ConversationChanges: Sendable {
        let previous: SnapshotTailOpLog.FileStamp?
        var rows = Set<String>()
        var deliveries = Set<String>()
    }

    private static let projected = Mutex([URL: (revision: SnapshotTailOpLog.FileStamp, contacts: Set<String>)]())

    func recordExperiences(_ rows: [AgentConversationRecord], dropped: Bool = false, changes: ConversationChanges? = nil,
                           revision: SnapshotTailOpLog.FileStamp? = nil, birth: (id: String, sources: [String], cause: String)? = nil) {
        let root = root
        ExperienceStore.record(root, "agent-conversations") { store in
            let prior = dropped ? nil : Self.projected.withLock { $0.removeValue(forKey: root) }
            let delta = prior != nil && prior?.revision == changes?.previous ? changes : nil
            let open = try await store.open()
            var messages: [String: [Experience]] = [:]
            for experience in open where experience.kind == .message {
                for ref in experience.evidence where ref.source == "agents/conversations" {
                    messages[ref.id, default: []].append(experience)
                }
            }
            let published = try await Self.noteHeldDeliveries(rows, sends: delta?.deliveries, in: store, dataRoot: root)
            let contacts = Set(try AgentPeerStore(dataRoot: root).list().map { "peer:" + $0.id })
            let contactsChanged = prior?.contacts != contacts, standing = Set(open.map(\.id))
            let begun = try await store.recorded(rows.filter { contactsChanged || delta?.rows.contains($0.id) != false }.map(\.operationID))
                .union(standing)
            for row in rows {
                let changed = contactsChanged || delta?.rows.contains(row.id) != false
                let pending = messages[row.id] ?? []
                guard changed || !pending.isEmpty else { continue }
                let evidence = Experience.Ref(source: "agents/conversations", id: row.id)
                let abandoned = dropped || row.stop?.detail == DataRootLife.stoppedReason
                    || (!row.agent.hasPrefix("peer:") && !row.agent.hasPrefix("bot:"))
                    || (row.agent.hasPrefix("peer:") && !contacts.isEmpty && !contacts.contains(row.agent))
                let queued = Set((row.queued ?? []).map(\.id))
                for experience in pending {
                    if experience.evidence.contains(HeldSends.evidence(experience.id)) {
                        if abandoned {
                            let held = HeldSends(dataRoot: root)
                            do { try await held.offerSilence(held.read(experience.id), row: row, sourceEnded: true) }
                            catch { nativeLog("Unanswered send %@ could not be offered: %@", experience.id, error.localizedDescription) }
                        }
                        try await HeldSends.settle(experience, in: store, dataRoot: root)
                        continue
                    }
                    guard abandoned || (experience.id != row.operationID && !queued.contains(experience.id)) else { continue }
                    let exchange = row.exchanges?.last { $0.id == experience.id }
                    let accepted = row.acceptedHeldSend(experience.id) || exchange?.replied == true
                        || (exchange?.expectsReply == false && ["delivered", "read"].contains(exchange?.status ?? ""))
                    if !abandoned, !accepted, let exchange, Self.retainsHeldDelivery(exchange.status),
                       exchange.phase != "stopped", HeldSends(dataRoot: root).read(experience.id).withdrawn == nil { continue }
                    try await Self.settleExperience(experience, in: store, accepted: accepted, evidence: evidence)
                }
                if abandoned { continue }
                for send in pending {
                    let id = send.id
                    guard let obligations = row.settledObligations?[id], let experience = try await store.experience(id) else { continue }
                    for (key, obligation) in obligations where experience.owes[key]?.phase.isSettled == false {
                        let change: ExperienceStore.Change = if let reason = obligation.reason {
                            .letGo(key: key, reason: reason)
                        } else { .obligation(key: key, phase: obligation.phase, evidence: obligation.evidence) }
                        try await store.append([change], to: id)
                    }
                }
                let destination = "agent:" + row.agent
                for item in row.queued ?? [] {
                    guard changed || pending.contains(where: { $0.id == item.id }) else { continue }
                    let experience = Experience(id: item.id, kind: .message, cause: item.cause.map { [$0] } ?? [],
                        evidence: [.init(source: "agents/conversations", id: row.id), .init(source: "door", id: row.sourceSurface)],
                        addressedTo: [destination], owes: ["deliver": .init(to: "conversation:" + row.id), "accept": .init(to: destination),
                            "answer": .init(to: destination)], steeredBy: item.steeredBy ?? ["unrecorded"])
                    if try await store.experience(experience.id) == nil { try await store.begin(experience) }
                    let words = item.text + (item.held.map { "\n\n" + $0 } ?? "")
                    try await store.append([.face(.init(words: TurnSecretRedactor.redactText(words), artifacts: [],
                        from: item.byPerson == true ? "person" : "self"))], to: item.id)
                    if item.notSentReason != nil, let current = try await store.experience(item.id) {
                        try await Self.settleExperience(current, in: store, accepted: false, evidence: evidence, reason: .failed)
                    }
                }
                guard changed || pending.contains(where: { $0.id == row.operationID }) else { continue }
                let exchange = row.exchanges?.last { $0.id == row.operationID }
                let known = begun.contains(row.operationID)
                guard known ? standing.contains(row.operationID) : exchange != nil || ["sending", "waiting"].contains(row.phase) else { continue }
                let sent = birth.flatMap { $0.id == row.operationID ? $0 : nil }
                let experience = Experience(id: row.operationID, kind: .message, cause: sent.map { [$0.cause] } ?? [],
                    evidence: [.init(source: "agents/conversations", id: row.id), .init(source: "door", id: row.sourceSurface)],
                    addressedTo: [destination], owes: ["accept": .init(to: destination), "answer": .init(to: destination)],
                    steeredBy: sent?.sources ?? ["unrecorded"])
                if !known { try await store.begin(experience) }
                let byPerson = exchange?.byPerson ?? row.personInitiated
                if exchange?.promptRow == nil {
                    try await store.append([.face(.init(words: TurnSecretRedactor.redactText(exchange?.prompt ?? ""),
                        artifacts: [], from: byPerson == true ? "person" : "self"))], to: experience.id)
                }
                let mark = HeldSends.evidence(experience.id)
                if AgentConversationSession.heldSend(row), try await store.experience(experience.id)?.evidence.contains(mark) == false {
                    try await store.append([.evidence(mark)], to: experience.id)
                }
                let held = try await store.experience(experience.id)?.evidence.contains(mark) == true
                let message = AgentMessageStanding.current(row, contact: row.name, root: root)
                let delivery = AgentConversationDelivery.of(row, standing: message)
                if !held, [.failed, .notDelivered].contains(delivery) {
                    if let current = try await store.experience(experience.id) {
                        try await Self.settleExperience(current, in: store, accepted: false, evidence: evidence,
                            reason: .failed, receivedResponse: row.peerRefused)
                    }
                }
                if row.phase != "sending", message?.heard == true, try await store.experience(
                    experience.id)?.owes["accept"]?.phase.isSettled == false {
                    try await store.append([.obligation(key: "accept", phase: .accepted,
                        evidence: .init(source: "agents/conversations", id: row.id))], to: experience.id)
                }
                if held, let now = try await store.experience(experience.id) {
                    try await HeldSends.settle(now, in: store, dataRoot: root)
                    continue
                }
                guard try await store.experience(experience.id)?.owes["answer"]?.phase.isSettled == false else { continue }
                if delivery == .answered || (!row.awaitsReply && message?.departure == .left) {
                    try await store.append([.obligation(key: "answer", phase: .accepted,
                        evidence: .init(source: "agents/conversations", id: row.id))], to: experience.id)
                }
            }
            if published, let revision { Self.projected.withLock { $0[root] = (revision, contacts) } }
        }
    }

    private static func settleExperience(_ experience: Experience, in store: ExperienceStore, accepted: Bool,
        evidence: Experience.Ref, reason: ObligationPhase.LetGo = .abandoned, receivedResponse: Bool = false) async throws {
        let changes: [ExperienceStore.Change] = experience.owes.compactMap { key, obligation in
            guard !obligation.phase.isSettled else { return nil }
            return accepted || receivedResponse && key == "accept" ? .obligation(key: key, phase: .accepted, evidence: evidence)
                : .letGo(key: key, reason: reason)
        }
        if !changes.isEmpty { try await store.append(changes, to: experience.id) }
    }
}
