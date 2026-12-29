import Foundation
import CryptoKit
import DeskCore
import NativeAgentShared
import SenseCore
import PersistenceCore
// Blueprint: | `DeskNeedsUser.swift` | One Desk question per occurrence of an item's wait on the user, read whole from the experience store; wording changes refresh it, the user's answer holds for the rest of that wait, and the wait ending or the item leaving the Desk closes it |

actor DeskNeedsUser {
    private let dataRoot: URL
    private enum Wait: Equatable {
        case unknown
        case asking(String)
    }
    private var waits: [String: Wait]?
    private var excludedAnswers: Set<String> = []
    private(set) var failure: String?

    static let summaryLimit = 500
    static let waitEnded = "wait_ended"

    init(dataRoot: URL) { self.dataRoot = dataRoot }

    static func isOpen(_ question: Experience) -> Bool { question.owes["decide"]?.phase.isSettled == false }

    static func answerHolds(_ question: Experience, excluding: Set<String>) -> Bool {
        if let ref = question.owes["decide"]?.evidence, ref.source == Matter.approvals, excluding.contains(ref.id) { return false }
        return question.progress != waitEnded && (DeskWaitRow.answeredByUser(question) || question.outcome?.domain == ForPerson.person)
    }

    struct EvaluationFailure: LocalizedError {
        let causes: [String]
        var errorDescription: String? { causes.joined(separator: "; ") }
    }

    func evaluate(items: [DeskItem], excluding: Set<String>) async throws {
        var next: [String: Wait] = [:]
        for item in items {
            switch OwnerAttentionPolicy.waitsOnOwner(item, dataRoot: dataRoot) {
            case nil: next[item.handle] = .unknown
            case false?: continue
            case true?:
                let reason = (item.blockedReason ?? item.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                next[item.handle] = .asking(reason.isEmpty ? item.title : item.title + " — " + reason)
            }
        }
        guard failure != nil || waits != next || excludedAnswers != excluding else { return }
        waits = next
        excludedAnswers = excluding
        let forPerson = ForPerson.at(dataRoot)
        let questions: [Experience]
        do { questions = try await forPerson.matters(from: "needs_user") }
        catch {
            failure = error.localizedDescription
            nativeLog("needs_user: questions unavailable: %@", error.localizedDescription)
            throw error
        }
        var asked: [String: [Experience]] = [:]
        for question in questions {
            for handle in Set(question.evidence.filter { $0.source == "desk" }.map(\.id)) { asked[handle, default: []].append(question) }
        }
        var causes: [String] = []
        for handle in Set(next.keys).union(asked.keys).sorted() {
            let body: String?
            switch next[handle] {
            case .unknown?: continue
            case .asking(let words)?: body = words
            case nil: body = nil
            }
            do { try await settle(handle, asked: asked[handle] ?? [], body: body, excluding: excluding, forPerson) }
            catch {
                causes.append(handle + ": " + error.localizedDescription)
                nativeLog("needs_user: %@ question remains owed: %@", handle, error.localizedDescription)
            }
        }
        if !causes.isEmpty {
            let error = EvaluationFailure(causes: causes)
            failure = error.localizedDescription
            throw error
        }
        failure = nil
    }

    private func settle(_ handle: String, asked: [Experience], body: String?, excluding: Set<String>, _ forPerson: ForPerson) async throws {
        let evidence = Experience.Ref(source: "desk", id: handle)
        let open = asked.filter(Self.isOpen)
        let latest = asked.last
        let answered = open.isEmpty ? latest.flatMap { Self.answerHolds($0, excluding: excluding) ? $0 : nil } : nil
        guard let body else {
            for question in open { try await forPerson.answered(question.id, evidence: evidence) }
            if let answered { try await forPerson.mark(answered.id, progress: Self.waitEnded) }
            return
        }
        if answered != nil { return }
        let occurrence = SHA256Hex.encode(SHA256.hash(data: Data((handle + "\n" + (latest?.id ?? "")).utf8)).prefix(12))
        let id = open.last?.id ?? "needs_user:" + handle + ":" + occurrence
        try await forPerson.tell(Matter(id: id, form: .ask, from: "needs_user",
            title: "\(NotificationDefaults.agentDisplayName(dataRoot: dataRoot)) needs you",
            summary: MobileDeskProjectionBounds.clipped(body, to: Self.summaryLimit), words: body,
            open: "page:desk/" + handle, evidence: [evidence]), doors: Door.person(thread: nil))
        for question in open where question.id != id { try await forPerson.answered(question.id, evidence: evidence) }
    }
}
