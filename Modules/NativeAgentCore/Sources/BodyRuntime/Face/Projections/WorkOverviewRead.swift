import Foundation
import MacNerves
import DeskCore
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `WorkOverviewRead.swift` | `WorkOverviewRead`, `project`, `row`, `text`; what the user has to decide, with its question first, and the agent's jobs at work |

public enum WorkOverviewRead {
    static let needsYouLimit = 12

    static func project(board: DeskBoardRead, waiting: WaitingList.Reading, experiences: [Experience],
                        unavailable: [String], now: Date) -> WorkOverview {
        typealias Candidate = (reference: WorkOverviewReference, updatedAt: String, render: () -> WorkOverviewRow)
        let needs = waiting.face.matters
        let onUser = waiting.face.records

        var current: [Candidate] = [], recent: [Candidate] = []
        let (evidence, carriedDeskIDs) = DeskMovementPresentation.movement(board.agentJobs.items, on: board.deskState)
        for job in board.agentJobs.items where !onUser.contains(job.id) {
            let result: Candidate = (.init(kind: .execution, id: job.id), NativeTimestampFormat.fractionalZulu(job.updatedAt), {
                Self.row(for: job)
            })
            if job.state.isTerminal { recent.append(result) } else { current.append(result) }
        }
        for item in board.deskState?.board.items ?? [] {
            guard !carriedDeskIDs.contains(item.handle), !onUser.contains(item.handle) else { continue }
            let result: Candidate = (.init(kind: .desk, id: item.handle), item.closedAt ?? item.updatedAt, {
                Self.row(for: item, evidence: evidence[item.handle], now: now)
            })
            if item.status.isTerminal { recent.append(result) } else { current.append(result) }
        }
        func selected(_ rows: [Candidate], limit: Int) -> [WorkOverviewRow] {
            rows.sorted { $0.updatedAt == $1.updatedAt
                ? "\($0.reference.kind.rawValue):\($0.reference.id)" < "\($1.reference.kind.rawValue):\($1.reference.id)"
                : $0.updatedAt > $1.updatedAt }.prefix(limit).map { $0.render() }
        }
        var shown: [WorkOverviewRow] = []
        for matter in needs {
            if let entry = row(matter) { shown.append(entry) }
            if shown.count == needsYouLimit { break }
        }
        var overview = WorkOverview(capturedAt: NativeTimestampFormat.fractionalZulu(now),
                     now: selected(current, limit: 24), needsYou: shown,
                     recentlyDone: selected(recent, limit: 12), unavailable: unavailable,
                     omittedNow: max(0, current.count - 24), omittedNeedsYou: needs.count - shown.count,
                     omittedRecentlyDone: max(0, recent.count - 12))
        overview.experiences = experiences.map(\.mobile)
        overview.needsYouCounts = Dictionary(grouping: needs.compactMap { reference($0.kind) }, by: \.self)
            .mapValues(\.count)
        return overview
    }

    private static func reference(_ kind: WaitingMatter.Kind) -> WorkOverviewReference.Kind? {
        kind == .agent ? .execution : .init(rawValue: kind.rawValue)
    }

    private static func row(_ matter: WaitingMatter) -> WorkOverviewRow? {
        reference(matter.kind).map { kind in
            row(kind, matter.ref, matter.title, matter.detail, matter.state, matter.since, location: matter.location,
                detail: kind == .execution ? 4_000 : 1_000)
        }
    }

    static func row(waiting item: DeskItem) -> WorkOverviewRow {
        row(.desk, item.handle, item.title, item.blockedReason ?? item.summary ?? "", "Needs you", item.updatedAt, location: item.project, detail: .max)
    }

    private static func row(_ kind: WorkOverviewReference.Kind, _ id: String, _ title: String,
             _ text: String, _ state: String, _ updated: String,
             location: String? = nil, movement: String? = nil, detail: Int = 4_000) -> WorkOverviewRow {
        let safe = Self.safe(text)
        return .init(reference: .init(kind: kind, id: id),
              title: MobileDeskProjectionBounds.clipped(NativeAppSecretRedactor.redactText(title), to: 240),
              summary: MobileDeskProjectionBounds.clipped(safe, to: 360), detail: MobileDeskProjectionBounds.clipped(safe, to: detail),
              state: NativeAppSecretRedactor.redactText(state), updatedAt: updated,
              location: location.map(NativeAppSecretRedactor.redactText), movementAt: movement)
    }

    static func safe(_ text: String) -> String { TurnSecretRedactor.redactText(NativeAppSecretRedactor.redactText(text)) }

    static func executionID(_ job: AgentJob) -> String { WorkOverviewReference.Kind.execution.rawValue + ":" + job.id }

    static func needsUser(_ job: AgentJob) -> Bool { job.state == .needsYou && job.asks != .agent && !job.isContinuing }

    static func question(of job: AgentJob) -> String? {
        guard job.state == .needsYou, let request = job.request else { return nil }
        return request.title + (request.subject.map { " (" + $0 + ")" } ?? "")
    }

    public static func row(for job: AgentJob) -> WorkOverviewRow {
        let updated = NativeTimestampFormat.fractionalZulu(job.updatedAt)
        let first = job.currentBrief.split(whereSeparator: \.isNewline).first.map(String.init) ?? job.currentBrief
        return row(.execution, job.id, (job.isOwn ? "Your line: " : job.name + ": ") + first,
            [question(of: job), text(for: job)].compactMap { $0 }.joined(separator: "\n\n"), job.label, updated,
            location: job.desk.map { "Desk: " + $0 }, movement: job.moving ? updated : nil)
    }

    public static func row(for item: DeskItem, evidence: DeskExecutionEvidence?, now: Date) -> WorkOverviewRow {
        let state = DeskMovementPresentation.activity(item, evidence: evidence, now: now)
        return row(.desk, item.handle, item.title,
            item.summary ?? item.notes.last?.text ?? "",
            state.label, item.closedAt ?? item.updatedAt, location: item.project)
    }

    private static func pieces(of job: AgentJob) -> [(words: String, sources: [String])] {
        let theirs = job.isOwn ? [] : [job.agent]
        func piece(_ words: String, _ by: Bool) -> (words: String, sources: [String]) { (words, by ? theirs : []) }
        let uncertain = job.uncertain.map { piece($0, job.stopPending && job.attempt?.stopAnswer != nil) }
        guard job.state.isTerminal else {
            return [piece(job.currentBrief, false)]
                + (job.progressNote.map { [piece("Now: " + $0, job.codexWait == nil && !job.isChecking && job.isTheirs(.note))] } ?? []) + uncertain
        }
        var pieces = uncertain
        if let value = AgentJobs.smallValue(job) { pieces.insert((words: "Its answer: " + value, sources: job.reportSources), at: 0) }
        if let report = job.report, !report.text.isEmpty {
            pieces.append((words: report.text, sources: job.reportSources))
            if report.whole != nil { pieces.append(piece(excerpt(report), false)) }
        } else if job.report?.whole == nil { pieces.append(piece("No answer was recorded.", false)) }
        if let check = job.check { pieces.append(piece("What its check said: " + check.output, check.fromJobFolder)) }
        if let detail = job.detail, detail != job.ended { pieces.append(piece(detail, job.isTheirs(.detail))) }
        return pieces
    }

    private static func excerpt(_ report: AgentJob.Report) -> String {
        "This is an excerpt, the first \(report.text.count) characters. The whole answer is saved with this work, and its page on the Desk opens it."
    }

    public static func text(for job: AgentJob) -> String { pieces(of: job).map(\.words).joined(separator: "\n\n") }

    static func sources(for job: AgentJob, within limit: Int = .max) -> [String] {
        var shown = 0, sources: Set<String> = [], pieces = Self.pieces(of: job)
        if let asked = question(of: job) {
            pieces.insert((words: asked, sources: job.isTheirs(.title) || job.isTheirs(.subject) ? [job.agent] : []), at: 0)
        }
        for piece in pieces where shown < limit {
            sources.formUnion(piece.sources)
            shown += safe(piece.words).count + 2
        }
        return sources.sorted()
    }
}
