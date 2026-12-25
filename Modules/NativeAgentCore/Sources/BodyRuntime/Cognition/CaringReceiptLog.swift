import MindCore
import Foundation
import SenseCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `CaringReceiptLog.swift` | Read and amend checked caring receipts |


actor CaringReceiptLog {
    private let dataRoot: URL

    init(dataRoot: URL) { self.dataRoot = dataRoot }

    func record(
        _ request: CaringAppraisalRequest, heard: String, model: String?, surface: String,
        verdict: CaringAppraisalVerdict
    ) async {
        let at = Date()
        var row: [String: Any] = [
            "ts": NativeTimestampFormat.plainZulu(at),
            "turnAt": NativeTimestampFormat.plainZulu(request.at),
            "session": receiptSessionKey(request.session),
            "turn": request.turn,
            "relayed": request.relayed,
            "surface": surface,
            "model": model ?? "",
            "outcome": verdict.kind?.rawValue ?? "none",
            "why": verdict.why,
        ]
        if request.relayed { row["distinctness"] = verdict.distinctness.rawValue }
        do {
            try await store.note([ExperienceStore.Detail(source: "caring", at: at, subject: heard, kind: "caring.appraisal",
                                                        row: JSONSerialization.data(withJSONObject: row))])
        } catch { logFailure(error, session: receiptSessionKey(request.session), turn: request.turn) }
    }

    private func receiptSessionKey(_ session: String) -> String {
        String(session.prefix(8))
    }

    private var store: ExperienceStore { ExperienceStore.at(dataRoot) }

    func amendReceipt(heard: String, reading: OrganismCaringEvent.Reading, outcome: OrganismCaringEventOutcome,
                      tendernessAfter: Double) async {
        let (label, why): (String, String?) = switch outcome {
        case .dosed: ("dosed", nil)
        case .coalesced: ("coalesced", "same encounter already dosed — one encounter, one dose")
        case .refused: ("refused", "the organism is disabled — nothing was dosed")
        case .forgotten: ("refused", "the body was reset after this moment — it was not dosed into the body that replaced it")
        }
        await amend(heard: heard, session: receiptSessionKey(reading.session), turn: reading.turn,
                    label: label, why: why, tendernessAfter: tendernessAfter)
    }

    func amendReceiptRefused(session: String, turn: String, why: String, tendernessAfter: Double) async {
        await amend(heard: nil, session: receiptSessionKey(session), turn: turn,
                    label: "refused", why: why, tendernessAfter: tendernessAfter)
    }

    private func logFailure(_ error: Error, session: String, turn: String) {
        nativeLog("cognition: the caring receipt %@:%@ was not written: %@", session, turn, error.localizedDescription)
    }

    private func amend(heard: String?, session: String, turn: String, label: String, why: String?, tendernessAfter: Double) async {
        @Sendable func names(_ detail: ExperienceStore.Detail) throws -> Bool {
            guard let row = try JSONSerialization.jsonObject(with: detail.row) as? [String: Any] else {
                throw PersistenceCoreError.ioFailure("A caring detail in the experience record is not an object.")
            }
            return row["session"] as? String == session && row["turn"] as? String == turn
        }
        let missing = PersistenceCoreError.ioFailure("The caring appraisal for " + session + ":" + turn
            + " was not found in the experience record; reconcile the missing receipt without repeating the feeling or dose.")
        do {
            let subject: String
            if let heard {
                subject = heard
            } else {
                let query = ExperienceStore.DetailQuery(sources: ["caring"], kinds: ["caring.appraisal"], newestFirst: true)
                guard let appraisal = try await store.details(query).first(where: names) else { throw missing }
                subject = appraisal.subject
            }
            var row: [String: Any] = ["session": session, "turn": turn, "dosing": label, "tendernessAfter": tendernessAfter]
            if let why { row["dosingWhy"] = why }
            let detail = ExperienceStore.Detail(source: "caring", at: Date(), subject: subject, kind: "caring.dosing",
                                                row: try JSONSerialization.data(withJSONObject: row))
            try await store.note(detail) { details in
                var appraised = false
                var dosed = false
                for detail in details where detail.kind == "caring.appraisal" || detail.kind == "caring.dosing" {
                    guard try names(detail) else { continue }
                    if detail.kind == "caring.appraisal" { appraised = true } else { dosed = true }
                }
                guard appraised else { throw missing }
                return dosed
            }
        } catch { logFailure(error, session: session, turn: turn) }
    }
}
