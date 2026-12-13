import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentJobStore+Repair.swift` | Recover independently readable job records under the jobs lock |

extension AgentJobStore {
    static let repairAction = "agent.repair_jobs"

    func repairFailure(_ error: Error) -> ToolFailureError {
        let words = "Saved jobs are unavailable: \(error.localizedDescription). Call \(Self.repairAction) to recover readable jobs."
        return ToolFailureError(words, effects: .none, owner: fileURL.path,
            nextCall: ToolFailureError.call("app", ["action": .string(Self.repairAction)]), instruction: words)
    }

    func repairJobs() throws -> JSONValue {
        try locked {
            guard let bytes = try savedBytes(), (try? decodeJobs(bytes)) == nil else {
                return .object(["status": .string("ok"), "effects": .string("none"), "detail": .string("Saved jobs read cleanly.")])
            }
            guard bytes.count <= Self.readable else {
                throw ToolFailureError("The job file exceeds its safe read limit. The original was kept in place.",
                    effects: .none, owner: fileURL.path, status: .refused)
            }
            guard let records = (try? JSONValue.parse(bytes))?.arrayValue else {
                let archive = try DurableFiles.preserveDamagedFile(at: fileURL)
                return .object(["status": .string("refused"), "effects": .string("occurred"),
                    "preserved": .string(archive.path), "set_aside": .array([.string(fileURL.lastPathComponent)]),
                    "detail": .string("The saved array has no readable record boundaries. The original jobs were kept in place.")])
            }
            let decoder = JSONDecoder()
            let decoded = records.map { try? decoder.decode(AgentJob.self, from: $0.serializedData(pretty: false)) }
            let counts = Dictionary(grouping: decoded.compactMap { $0 }, by: \.id)
            var kept: [AgentJob] = []
            var rejected: [JSONValue] = []
            for (index, job) in decoded.enumerated() {
                if let job, AgentJob.isID(job.id), counts[job.id]?.count == 1 {
                    kept.append(job)
                } else {
                    let id = records[index].objectValue?["id"]?.stringValue
                    rejected.append(.object(["row": .int(Int64(index + 1)), "id": id.map(JSONValue.string) ?? .null]))
                }
            }
            let archive = try DurableFiles.preserveDamagedFile(at: fileURL)
            try save(kept)
            _ = try decodeJobs(Data(contentsOf: fileURL))
            return .object(["status": .string("ok"), "effects": .string("occurred"),
                "jobs_kept": .int(Int64(kept.count)), "set_aside": .array(rejected), "preserved": .string(archive.path)])
        }
    }
}
