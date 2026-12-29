import Foundation
import MindCore
import PersistenceCore
// Blueprint: | `AppToolExecutor+MindAnswers.swift` | What `mind.*` answers: one run of a mind owner and what each look found, the agent's body, misses, and `ThreadEntry`, a care of the agent's own |

struct MindRun: DoorAnswer {
    let detail: String
    let outcome: String
    let runId: String?

    init(_ result: MindClockResult) {
        detail = result.why
        outcome = result.outcome
        runId = result.fields["run_id"]?.stringValue
    }
}

struct CanonRun: DoorAnswer {
    let detail: String
    let outcome: String
    let proposals: [String]?
    let evaluatedWorks: Int?
    let graphAvailable: Bool?
    let auditPublished: Bool?
    let runId: String?

    init(_ result: MindClockResult) {
        let run = MindRun(result)
        detail = run.detail
        outcome = run.outcome
        proposals = result.texts("proposals")
        evaluatedWorks = result.count("evaluatedWorks")
        graphAvailable = result.fields["graphAvailable"]?.boolValue
        auditPublished = result.fields["auditPublished"]?.boolValue
        runId = run.runId
    }
}

struct HorizonRun: DoorAnswer {
    let detail: String
    let outcome: String
    let open: Int?
    let settled: Int?
    let expected: Int?
    let completeKinds: [String]?
    let incompleteKinds: [String]?
    let runId: String?

    init(_ result: MindClockResult) {
        let run = MindRun(result)
        detail = run.detail
        outcome = run.outcome
        open = result.count("open")
        settled = result.count("settled")
        expected = result.count("expected")
        completeKinds = result.texts("completeKinds")
        incompleteKinds = result.texts("incompleteKinds")
        runId = run.runId
    }
}

struct RhythmRun: DoorAnswer {
    let detail: String
    let outcome: String
    let felt: Int?
    let considered: Int?
    let path: String?
    let runId: String?

    init(_ result: MindClockResult) {
        let run = MindRun(result)
        detail = run.detail
        outcome = run.outcome
        felt = result.count("felt")
        considered = result.count("considered")
        path = result.fields["path"]?.stringValue
        runId = run.runId
    }
}

extension MindClockResult {
    fileprivate func count(_ name: String) -> Int? { fields[name]?.exactIntegerValue }
    fileprivate func texts(_ name: String) -> [String]? { fields[name]?.arrayValue?.compactMap(\.stringValue) }

    func outcome(of verb: MindClockVerb) throws -> QuietMindOutcome {
        guard ok, fields["preview"] != .bool(true) else { return (ok, why, json) }
        let told: any DoorAnswer = switch verb {
        case .canon: CanonRun(self)
        case .horizon: HorizonRun(self)
        case .rhythm: RhythmRun(self)
        case .maintenance, .residualRepair: MindRun(self)
        }
        return try told.outcome()
    }
}

struct MissesAnswer: DoorAnswer {
    let detail: String
    let lessons: [MemoryMissLesson]
}

public struct SleepAnswer: DoorAnswer {
    let detail: String
    let began: String

    public init(_ detail: String, began: String) {
        self.detail = detail
        self.began = began
    }
}

struct ThreadEntry: DoorThing {
    static let kind = "thread"
    static let identity = "about"

    let about: String?
    var open: [String]?
    var changed: Bool?
    let detail: String

    static func reply(to move: CognitiveCareMove, result: CognitiveCareMove.Outcome?, numbers: CareNumbers?) throws -> QuietMindOutcome {
        let care = result?.care, changed = result?.changed == true
        var detail: String
        if care == nil { detail = "I found no care to move. Give its full title in care." }
        else if !changed { detail = "I already did that." }
        else {
            detail = move.letsGo ? "I let it go and kept its story." : "I saved the change."
            let reason = move.letsGo || move.stance != nil ? move.because : nil
            let lengths: [(String, String?, Int)] = [
                ("unless", move.unless, CognitiveCare.stanceCharacters),
                ("stance", move.stance, CognitiveCare.stanceCharacters),
                ("because", reason, move.letsGo ? CognitiveCare.noteCharacters : CognitiveCare.stanceCharacters),
                ("question", move.question, CognitiveCare.openCharacters), ("outside", move.outside, CognitiveCare.openCharacters)
            ]
            for (field, text, length) in lengths {
                if let count = text?.count, count > length { detail += " I kept \(length) of \(count) characters of \(field)." }
            }
            if let failure = result?.selfFailure { detail += " I couldn’t update my self-knowledge. " + failure }
        }
        let open = move.letsGo && changed ? nil : care.map { CognitiveCare.told($0.questions, on: $0.id, numberedBy: numbers) }
        var reply = try Self(about: care?.about, open: open, changed: changed ? nil : false, detail: detail).outcome()
        if move.stance != nil, let view = care?.stance { reply.fields["unless"] = .string(view.wouldChangeMind) }
        if move.again { reply.fields["again"] = .bool(care?.again?.move == move.identity) }
        reply.fields["effects"] = .string(changed ? "occurred" : "none")
        reply.ok = result?.selfFailure == nil
        return reply
    }
}

struct BodyAnswer: DoorAnswer {
    let detail: String
    let organs: [OrganEntry]
    let felt: Int?
    let unreadable: [UnreadOrgan]
}

struct OrganEntry: Codable, Sendable {
    let organ: String
    let line: String
    let outcome: String
    let at: String
    let deviation: String?
    let next: String?
}

struct UnreadOrgan: Codable, Sendable {
    let organ: String
    let unreadable: String
}
