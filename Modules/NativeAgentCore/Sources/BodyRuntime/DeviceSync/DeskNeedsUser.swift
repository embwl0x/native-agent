import Foundation
import CryptoKit
import DeskCore
import NativeAgentShared
import SenseCore
import PersistenceCore
// Blueprint: | `DeskNeedsUser.swift` | Desk ask evaluation and observed evidence of questions and answers. |

/// ForPerson remembers which question was asked; an absent item never proves its question was answered.
actor DeskNeedsUser {
    private let dataRoot: URL
    private var pending: [DeskItem]?
    private var evaluating = false
    private(set) var failure: String?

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
            let matters: [Experience]
            do { matters = try await forPerson.matters() }
            catch {
                if pending == nil { pending = items }
                failure = error.localizedDescription
                nativeLog("needs_user: questions unavailable: %@", error.localizedDescription)
                throw error
            }
            var openMattersByHandle: [String: [Experience]] = [:]
            for matter in matters where matter.face?.from == "needs_user"
                && matter.owes["decide"]?.phase.isSettled == false {
                var handles = Set<String>()
                for ref in matter.evidence where ref.source == "desk" && handles.insert(ref.id).inserted {
                    openMattersByHandle[ref.id, default: []].append(matter)
                }
            }
            var failed: [DeskItem] = []
            var causes: [String] = []
            for item in items {
                do {
                    guard let waitsOnOwner = OwnerAttentionPolicy.waitsOnOwner(item, dataRoot: dataRoot) else { continue }
                    let openForItem = openMattersByHandle[item.handle]
                    if !waitsOnOwner && openForItem == nil { continue }
                    let evidence = Experience.Ref(source: "desk", id: item.handle)
                    let id: String?
                    if waitsOnOwner {
                        let question = item.title + "\n" + (item.blockedReason ?? item.summary ?? "")
                        let digest = SHA256.hash(data: Data(question.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
                        let matterID = "needs_user:" + item.handle + ":" + digest
                        id = matterID
                        let reason = (item.blockedReason ?? item.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let body = reason.isEmpty ? item.title : item.title + " — " + reason
                        try await forPerson.tell(Matter(id: matterID, form: .ask, from: "needs_user",
                            title: "\(NativeAgentNotificationDefaults.agentDisplayName(dataRoot: dataRoot)) needs you",
                            summary: MobileDeskProjectionBounds.clipped(body, to: 500), words: body,
                            open: "page:desk/" + item.handle, evidence: [evidence]), doors: Door.person(thread: nil))
                    } else {
                        id = nil
                    }
                    for old in openForItem ?? [] where !waitsOnOwner || old.id != id {
                        try await forPerson.answered(old.id, evidence: evidence)
                    }
                } catch {
                    failed.append(item)
                    causes.append(item.handle + ": " + error.localizedDescription)
                    nativeLog("needs_user: %@ question remains owed: %@", item.handle, error.localizedDescription)
                }
            }
            if !failed.isEmpty {
                if pending == nil { pending = failed }
                let error = EvaluationFailure(causes: causes)
                failure = error.localizedDescription
                throw error
            }
        }
        failure = nil
    }
}
