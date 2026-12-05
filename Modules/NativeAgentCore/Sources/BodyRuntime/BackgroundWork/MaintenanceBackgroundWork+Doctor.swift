import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import MindCore
import PersistenceCore
// Blueprint: | `MaintenanceBackgroundWork+Doctor.swift` | Register Doctor and publish or resolve its notice episodes |

extension MaintenanceBackgroundWork {
    public func makeAutoDoctorLoop(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        intervalSeconds: TimeInterval? = nil,
        freshMeasurement: Bool = false
    ) -> some LoopRunner {
        let config = DoctorReadout.readAutoDoctorConfig(dataRoot: dataRoot)
        let configuredInterval = config.intervalSeconds
            .map(TimeInterval.init)
            .flatMap { $0.isFinite && $0 >= 3600 ? $0 : nil }
        let interval = intervalSeconds ?? configuredInterval ?? (7 * 24 * 60 * 60)
        let checks = makeDoctorChecks(root: dataRoot, freshMeasurement: freshMeasurement)
        return DoctorAutoRunLoop(
            interval: interval,
            configuration: config,
            runChecks: { try await port.runAutoDoctor(checks: checks, dataRoot: dataRoot) },
            storage: { dataRoot.appendingPathComponent("doctor", isDirectory: true) }
        )
    }

    public func fileDoctorAsk(dataRoot: URL, rows: [CheckResult]) async -> Bool {
        // No measurements cannot prove the previous condition cleared.
        guard !rows.isEmpty else { nativeLog("[Doctor] ask clearance unavailable: no checks measured"); return false }
        do {
            let previous = try await ForPerson.at(dataRoot).matters().first { $0.face?.from == "doctor_ask" }
            if let previous, previous.progress != "resolved", previous.outcome?.domain != "doctor_ask" {
                let watched = previous.evidence.filter { $0.source == "doctor/latest.json" }.map(\.id)
                guard !watched.isEmpty, watched.allSatisfy({ id in
                    rows.contains { $0.id == id && ["healthy", "warning", "failing"].contains(DoctorPlainCopy.bucket(for: $0.status)) }
                }) else {
                    nativeLog("[Doctor] ask episode kept: its source checks are missing or unmeasured")
                    return false
                }
            }
            let requested = rows.filter(DoctorSafeRepairPolicy.isUserAsk).sorted { $0.id < $1.id }
            let asks: [JSONValue] = try requested.map { row in
                guard let action = row.human_action, !action.isEmpty else { throw JSONRow.Malformed.field("human_action") }
                return .object(["title": .string(row.title), "action": .string(action)])
            }
            guard !asks.isEmpty else {
                if let previous, previous.outcome?.domain != "doctor_ask", previous.progress != "resolved" {
                    let watched = previous.evidence.filter { $0.source == "doctor/latest.json" }.map(\.id)
                    guard watched.allSatisfy({ id in rows.contains { $0.id == id && DoctorPlainCopy.bucket(for: $0.status) == "healthy" } })
                    else {
                        nativeLog("[Doctor] ask episode kept: its source checks have not measured recovery")
                        return false
                    }
                }
                try await BodyNotice.resolve(key: "doctor-ask", from: "doctor_ask", dataRoot: dataRoot)
                return true
            }
            let content = try await port.assistanceCard(dataRoot: dataRoot,
                input: .object(["kind": .string("doctor"), "asks": .array(asks)]))
            try await BodyNotice.tell(key: "doctor-ask", from: "doctor_ask",
                finding: try JSONValue.array(requested.map { .string($0.id) } + asks).serialize(pretty: false), dataRoot: dataRoot) { id in
                try await port.tell(Matter(id: id, form: .ask, from: "doctor_ask",
                    title: content.title, summary: content.summary, words: content.detail,
                    open: "page:doctor", choices: [.init(id: "archive", label: "Archive"), .init(id: "dismiss", label: "Dismiss")],
                    evidence: requested.map { .init(source: "doctor/latest.json", id: $0.id) }),
                    dataRoot: dataRoot, reach: .person(from: nil), turn: nil)
            }
            return true
        } catch {
            nativeLog("[Doctor] sign-in ask could not be told: %@", error.localizedDescription)
            return false
        }
    }
}
