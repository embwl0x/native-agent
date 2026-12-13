import Foundation
import CryptoKit
import DeskCore
import NativeAgentShared
import SenseCore
import PersistenceCore
// Blueprint: | `DeskNeedsUser.swift` | One Desk question per occurrence of an item's wait on the user, read whole from the experience store; wording changes refresh it, the user's answer holds for the rest of that wait, and the wait ending or the item leaving the Desk closes it |

actor DeskNeedsUser {
    private let dataRoot: URL
    private var pending: [DeskItem]?
    private var evaluating = false
    private(set) var failure: String?

    static let summaryLimit = 500
    static let waitEnded = "wait_ended"

    init(dataRoot: URL) { self.dataRoot = dataRoot }

    struct EvaluationFailure: LocalizedError {
        let causes: [String]
        var errorDescription: String? { causes.joined(separator: "; ") }
    }

    func evaluate(items: [DeskItem]) async throws {
        pending = items
        guard !evaluating else { return }
        evaluating = true
        defer { evaluating = false }
        while let items = pending {
            pending = nil
            let forPerson = ForPerson.at(dataRoot)
            let questions: [Experience]
            do { questions = try await forPerson.matters(from: "needs_user") }
            catch {
                if pending == nil { pending = items }
                failure = error.localizedDescription
                nativeLog("needs_user: questions unavailable: %@", error.localizedDescription)
                throw error
            }
            var asked: [String: [Experience]] = [:]
            for question in questions {
                for handle in Set(question.evidence.filter { $0.source == "desk" }.map(\.id)) { asked[handle, default: []].append(question) }
            }
            var failed: [DeskItem] = []
            var causes: [String] = []
            for item in items {
                do {
                    guard let waitsOnOwner = OwnerAttentionPolicy.waitsOnOwner(item, dataRoot: dataRoot) else { continue }
                    try await settle(item.handle, asked: asked[item.handle] ?? [], waiting: waitsOnOwner ? item : nil, forPerson)
                } catch {
                    failed.append(item)
                    causes.append(item.handle + ": " + error.localizedDescription)
                    nativeLog("needs_user: %@ question remains owed: %@", item.handle, error.localizedDescription)
                }
            }
            let present = Set(items.map(\.handle))
            for (handle, questions) in asked where !present.contains(handle) {
                do { try await settle(handle, asked: questions, waiting: nil, forPerson) } catch {
                    causes.append(handle + ": " + error.localizedDescription)
                    nativeLog("needs_user: %@ question remains owed: %@", handle, error.localizedDescription)
                }
            }
            if !causes.isEmpty {
                if pending == nil, !failed.isEmpty { pending = failed }
                let error = EvaluationFailure(causes: causes)
                failure = error.localizedDescription
                throw error
            }
        }
        failure = nil
    }

    private func settle(_ handle: String, asked: [Experience], waiting item: DeskItem?, _ forPerson: ForPerson) async throws {
        let evidence = Experience.Ref(source: "desk", id: handle)
        let open = asked.filter { $0.owes["decide"]?.phase.isSettled == false }
        let latest = asked.last
        let answeredByUser = latest.map { question in
            question.owes["decide"]?.phase.isSettled == true && question.owes["decide"]?.evidence?.source != "desk"
        } == true
        guard let item else {
            for question in open { try await forPerson.answered(question.id, evidence: evidence) }
            if open.isEmpty, answeredByUser, let latest, latest.progress != Self.waitEnded {
                try await forPerson.mark(latest.id, progress: Self.waitEnded)
            }
            return
        }
        if open.isEmpty, answeredByUser, latest?.progress != Self.waitEnded { return }
        let occurrence = SHA256.hash(data: Data((handle + "\n" + (latest?.id ?? "")).utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
        let id = open.last?.id ?? "needs_user:" + handle + ":" + occurrence
        let reason = (item.blockedReason ?? item.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = reason.isEmpty ? item.title : item.title + " — " + reason
        try await forPerson.tell(Matter(id: id, form: .ask, from: "needs_user",
            title: "\(NotificationDefaults.agentDisplayName(dataRoot: dataRoot)) needs you",
            summary: MobileDeskProjectionBounds.clipped(body, to: Self.summaryLimit), words: body,
            open: "page:desk/" + handle, evidence: [evidence]), doors: Door.person(thread: nil))
        for question in open where question.id != id { try await forPerson.answered(question.id, evidence: evidence) }
    }
}
