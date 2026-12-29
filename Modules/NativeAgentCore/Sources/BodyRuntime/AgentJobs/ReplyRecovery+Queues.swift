import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `ReplyRecovery+Queues.swift` | Reconcile marked replies and the two findings for each affected contact, including the last resolution. |

extension ReplyRecovery {
    private struct Prior: Decodable, Sendable {
        struct Store: Decodable, Sendable {
            let carded_ids: Set<String>
            let carded_outcomes: [String: String]?
        }
        let version: Int
        let stores: [String: Store]

        func handled(_ reply: ReplyReceipt) -> Bool {
            guard let store = stores[reply.source], store.carded_ids.contains(reply.id) else { return false }
            guard let outcome = store.carded_outcomes?[reply.id] else { return true }
            switch reply.standing {
            case .delivered: return outcome == "succeeded"
            case .failed: return outcome == "failed"
            case .unconfirmed: return outcome == "unknown"
            case .released, .stopped, .owed: return true
            }
        }
    }

    private var priorFile: URL { dataRoot.appendingPathComponent("logs/delegation_outcome_cursor.json") }

    private func prior() throws -> Prior? {
        let file: FileHandle
        do { file = try DurableFiles.openRegularFeed(priorFile) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
        defer { try? file.close() }
        let earlier = try JSONDecoder().decode(Prior.self, from: file.readToEnd() ?? Data())
        guard earlier.version == 1, earlier.stores.values.allSatisfy({ store in
            !store.carded_ids.contains("") && store.carded_outcomes?.values.allSatisfy {
                ["succeeded", "failed", "delivery_lost", "unknown"].contains($0)
            } != false
        }) else { throw CocoaError(.fileReadCorruptFile) }
        return earlier
    }

    func reconcileChanges(launch: Bool) async throws {
        let asked = Asked.at(dataRoot)
        let life = try DataRootLife.current(in: dataRoot)
        var failures: [String] = [], rows: [ReplyReceipt] = [], unreadable = Set<String>()
        for saved in try asked.replyChanges() {
            do {
                if let reply = try ReplyReceipt(saved, life: life, root: dataRoot, reconciling: true) { rows.append(reply) }
            } catch {
                unreadable.insert(saved.row.key)
                failures.append("\(saved.door.rawValue) \(saved.row.key): \(error.localizedDescription)")
            }
        }
        guard launch || !failures.isEmpty || rows.contains(where: { $0.revision != nil }) else { return }
        let importing = rows.contains { $0.revision == "prior" }
        let imported = Result { importing ? try prior() : nil }
        if case .failure(let error) = imported { failures.append("Prior reply acknowledgments: \(error.localizedDescription)") }
        let contacts = Result { try AgentPeerStore(dataRoot: dataRoot).list() }
        if case .failure(let error) = contacts { failures.append("Contact names: \(error.localizedDescription)") }
        let names = (try? contacts.get()) ?? []
        var held: DeskHoldConflict?
        var handled: [ReplyReceipt] = []
        var peers = Dictionary(grouping: rows, by: \.destination)
        if launch, peers["self"] == nil { peers["self"] = [] }
        var uncertain = Set<String>()
        if !unreadable.isEmpty {
            for item in try await DeskStore(dataRoot: dataRoot).liveState().items where !item.status.isTerminal {
                if let key = item.findingKey, item.refs.contains(where: { unreadable.contains(ReplyCompletionLedger.State.key($0.refId)) }) {
                    uncertain.insert(key)
                }
            }
        }
        for (peer, replies) in peers {
            let pending = replies.filter { $0.revision != nil }
            guard launch || !pending.isEmpty, !replies.contains(where: \.inFlight) else { continue }
            try Task.checkCancellation()
            let id = peer.hasPrefix("peer:") ? String(peer.dropFirst(5)) : peer
            let name = names.first { $0.id == id }?.name ?? (peer.hasPrefix("bot-run:") ? "a helper" : peer)
            var settled: [ReplyReceipt] = []
            for reply in pending {
                if reply.revision == "prior", reply.motor != nil {
                    guard case .success(let earlier) = imported else { continue }
                    if earlier?.handled(reply) != false {
                        settled.append(reply)
                        continue
                    }
                }
                if let motor = reply.motor, dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL {
                    await port.observeMotorActionState(motor)
                }
                if reply.standing == .failed, !reply.attentionReturn {
                    do {
                        try await Attention.postChecked(Happening(.returned, subject: "wake:" + peer, door: "delegation:" + reply.source,
                            words: "\(name)'s wake failed", once: "wake-failed:" + reply.identity), dataRoot: dataRoot)
                    } catch {
                        failures.append("Failed reply wake for \(peer): \(error.localizedDescription)")
                        continue
                    }
                }
                settled.append(reply)
            }
            let owedKey = "delivery-residue|" + peer, failedKey = "delivery-failed-before-answer|" + peer
            var complete = true
            if !uncertain.contains(owedKey) {
                do { try await reconcileOwed(key: owedKey, name: name, owed: replies.filter(\.owed)) }
                catch is CancellationError { throw CancellationError() }
                catch let conflict as DeskHoldConflict { complete = false; held = conflict }
                catch { complete = false; failures.append("Replies owed to \(peer): \(error.localizedDescription)") }
            } else { complete = false }
            if !uncertain.contains(failedKey) {
                do {
                    let failed = try await unanswered(replies.filter { $0.standing == .failed && !$0.attentionReturn }, key: failedKey)
                    try await fileFailedReplies(failed.map { (path: nil, at: $0.updated) }, deliveryRefs: refs(failed),
                                                route: peer, destination: "to " + name)
                } catch is CancellationError { throw CancellationError() }
                catch let conflict as DeskHoldConflict { complete = false; held = conflict }
                catch { complete = false; failures.append("Failed replies to \(peer): \(error.localizedDescription)") }
            } else { complete = false }
            if complete { handled += settled }
        }
        try asked.acknowledge(handled)
        if importing, case .success(.some) = imported, try !asked.hasPriorReplies() {
            try FileManager.default.removeItem(at: priorFile)
        }
        if !failures.isEmpty { throw PersistenceCoreError.ioFailure(failures.joined(separator: "\n")) }
        if let held { throw held }
    }

    private func refs(_ rows: [ReplyReceipt]) -> [DeskRef] {
        Set(rows.map(\.id)).sorted().map { DeskRef(refId: $0, kind: .trace(id: $0, kind: "reply_delivery")) }
    }

    private func closed(_ key: String) async throws -> DeskItem? {
        let items = try await DeskStore(dataRoot: dataRoot).liveState().items.filter { $0.project == BodyQueue.project && $0.findingKey == key }
        return items.contains { !$0.status.isTerminal } ? nil : items.first
    }

    private func unanswered(_ failed: [ReplyReceipt], key: String) async throws -> [ReplyReceipt] {
        guard !failed.isEmpty, let closed = try await closed(key) else { return failed }
        let named = Set(refs(failed).filter { ref in closed.refs.contains { $0.kind == ref.kind } }.map(\.refId))
        let released = try await ReplyCompletionLedger.letGoReplies(deliveryIDs: named, outcome: closed.summary ?? closed.title, dataRoot: dataRoot)
        return failed.filter { !released.contains($0.id) }
    }

    private func resolve(_ key: String, note: String) async throws {
        guard try await BodyQueue.resolve(key: key, note: note, dataRoot: dataRoot) else {
            throw PersistenceCoreError.ioFailure("The reply finding \(key) is still open on the Desk.")
        }
    }

    private func reconcileOwed(key: String, name: String, owed: [ReplyReceipt]) async throws {
        if owed.isEmpty {
            try await resolve(key, note: "No saved answers remain owed.")
        } else {
            let references = refs(owed)
            if let previous = try await closed(key), references.allSatisfy({ ref in previous.refs.contains { $0.kind == ref.kind } }) { return }
            let causes = Set(owed.compactMap(\.cause)).sorted()
            let detail = causes.isEmpty ? "No delivery was confirmed." : causes.joined(separator: " ")
            _ = try await BodyQueue.file(BodyFinding(key: key,
                title: "Replies owed to " + name,
                summary: "\(owed.count) saved replies to \(name) remain owed. " + detail
                    + " Use desk.wait {handle, on: id} or reply.let_go {id, reason}.",
                owner: .agent, refs: references, source: .loop), dataRoot: dataRoot, refreshRefs: true)
        }
    }

    func fileFailedReplies(_ records: [(path: URL?, at: String?)], deliveryRefs: [DeskRef] = [], route: String,
                           destination: String) async throws {
        let key = "delivery-failed-before-answer|" + route
        guard !records.isEmpty else {
            let note = "No replies \(destination) remain failed before an answer."
            try await resolve(key, note: note)
            return
        }
        var ordered: [(path: URL?, date: Date?)] = records.map { record in
            (path: record.path, date: record.at.flatMap(DeskClock.parseISO))
        }
        ordered.sort { lhs, rhs in
            if lhs.date == rhs.date { return (lhs.path?.path ?? "") < (rhs.path?.path ?? "") }
            if let left = lhs.date, let right = rhs.date { return left > right }
            return lhs.date != nil
        }
        let dated = ordered.compactMap(\.date)
        let undated = ordered.count - dated.count
        let span = dated.first.flatMap { newest in dated.last.map { oldest in
            " (\(DeskClock.dayStamp(oldest)) – \(DeskClock.dayStamp(newest)))"
        } } ?? ""
        let missingDates = undated == 0 ? "" : "; \(undated) delivery timestamps unavailable — inspect their records"
        var seen = Set<URL>()
        let refs = deliveryRefs + ordered.compactMap(\.path).filter { seen.insert($0).inserted }.prefix(12).map {
            DeskRef(refId: $0.path, kind: .file(path: $0.path, line: nil, label: nil))
        }
        if !refs.isEmpty, let closed = try await closed(key), refs.allSatisfy({ ref in closed.refs.contains { $0.kind == ref.kind } }) { return }
        let title = "Replies \(destination) failed before an answer"
        _ = try await BodyQueue.file(BodyFinding(key: key, title: title,
            summary: "\(records.count) replies \(destination) failed before an answer\(span)\(missingDates) — inspect or let go",
            owner: .agent, refs: refs, source: .loop), dataRoot: dataRoot, refreshRefs: true)
    }
}
