import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJobs+Receipt.swift` | The one receipt of the lines an await ended on: how each ended, its checked answer when small, what is uncertain and how to read the rest are placed first, and the long report takes what is left and says it is an excerpt |

extension AgentJobs {
    static let receiptRoom = 7_000
    static let valueRoom = 600

    static func longValue(_ job: AgentJob) -> String? {
        guard let report = job.report, report.valueInReport == true || report.value != nil && smallValue(job) == nil else { return nil }
        return "The answer is valid against the shape you asked for. It is too long to repeat here"
            + (!report.truncated || report.whole != nil ? " and is whole in the report."
                : report.value != nil ? " and is kept whole as value in agent.read, though only part of the report was kept."
                : ", and it could not be kept whole: only part of the report was saved.")
    }

    static func smallValue(_ job: AgentJob) -> String? {
        job.report?.value.flatMap { try? $0.serialize(pretty: false) }.flatMap { $0.count <= valueRoom ? $0 : nil }
    }

    static func receipt(_ ended: [AgentJob], beside answer: JobsAwaited, reading turn: Turn,
                        dataRoot: URL) throws -> (rows: [JobEntry], whole: [AgentJob])? {
        func size(_ part: some DoorAnswer) throws -> Int { try JSONValue.object(part.fields()).serialize(pretty: false).count }
        var rows = ended.map { job in
            var row = JobEntry(job)
            (row.whole, row.readWith) = (false, job.readWith)
            return row
        }
        var beside = answer
        beside.ended = rows
        var room = try receiptRoom - size(beside)
        guard room >= 0 else { return nil }
        var sizes = try rows.map { try size($0) }
        func place(at index: Int, _ part: (inout JobEntry) -> Void) throws -> Bool {
            var row = rows[index]
            part(&row)
            let next = try size(row)
            let cost = next - sizes[index]
            guard cost <= room else { return false }
            rows[index] = row
            sizes[index] = next
            room -= cost
            return true
        }
        let views = ended.map { view($0, jobs: nil, dataRoot: dataRoot, reading: turn, whole: true) }
        for (index, job) in ended.enumerated() {
            let seen = views[index]
            if seen.value != nil {
                if smallValue(job) != nil { _ = try place(at: index) { $0.value = seen.value } }
                else { _ = try place(at: index) { $0.valueInReport = longValue(job) } }
            }
            if let error = seen.valueError { _ = try place(at: index) { $0.valueError = error } }
            if rows[index].valueInReport == nil, let note = seen.valueInReport { _ = try place(at: index) { $0.valueInReport = note } }
            if let uncertain = seen.uncertain { _ = try place(at: index) { $0.uncertain = uncertain } }
        }
        var whole: [AgentJob] = []
        for (index, job) in ended.enumerated() {
            let seen = views[index]
            func part<Value>(_ key: WritableKeyPath<JobEntry, Value?>) -> ((inout JobEntry) -> Void)? {
                guard let value = seen[keyPath: key] else { return nil }
                return { $0[keyPath: key] = value }
            }
            let parts = [part(\.steeredBy), part(\.steeredByTrusted), part(\.detail), part(\.check),
                         part(\.ranAs), part(\.as), part(\.deliverables)].compactMap { $0 }
            if seen.report?.truncated != true, try place(at: index, { row in
                for part in parts { part(&row) }
                row.report = seen.report
                row.value = seen.value
                row.valueError = seen.valueError
                row.valueInReport = row.valueInReport ?? seen.valueInReport
                row.whole = true
            }) {
                whole.append(job)
                continue
            }
            for part in parts { _ = try place(at: index, part) }
            if let report = seen.report, let part = try excerpt(report, within: room / (ended.count - index)) {
                _ = try place(at: index) { $0.report = part }
            }
        }
        for (index, job) in ended.enumerated() {
            let seen = views[index]
            if rows[index].whole == true {
                if let accept = seen.acceptWith { _ = try place(at: index) { $0.acceptWith = accept } }
                else if let judgment = job.judgment { _ = try place(at: index) { $0.judgment = judgment } }
            }
            if let next = seen.continueWith { _ = try place(at: index) { $0.continueWith = next } }
        }
        return (rows, whole)
    }

    private static func excerpt(_ report: JobEntry.Report, within room: Int) throws -> JobEntry.Report? {
        guard !report.text.isEmpty else { return nil }
        let count = report.text.count
        var length = min(count, room)
        while length >= 200 {
            var part = report
            part.text = String(report.text.prefix(length))
            part.truncated = true
            part.excerpt = "The first \(length) of \(count) characters. read_with opens the whole of what was saved."
            if try JSONValue.object(part.fields()).serialize(pretty: false).count + 11 <= room { return part }
            length = length * 3 / 4
        }
        return nil
    }
}
