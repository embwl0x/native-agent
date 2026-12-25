import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `WaitingList+Matters.swift` | Which held records wait on the user, each once and whole: a pending approval owns the Inbox ask, job card and Desk wait that mirror it, a Desk item owns its question, every asking for the same grant is one matter its newest leads, an ask whose approval is gone says so and can be let go, each phone waiting to pair is its own, another agent's session that waits on the user is one with its question and where to answer it, and one still waits until it is answered, let go or withdrawn; whose words each carries, and the conversation its card stands in |

extension WaitingList {
    struct Owed: Sendable, Equatable {
        var cards: [String: String] = [:]
        var questions: [String: String] = [:]
    }

    static func matters(_ held: Held, dataRoot: URL) -> (matters: [WaitingMatter], owed: Owed) {
        let filed = Dictionary((held.approvals ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pending = (held.approvals ?? []).filter {
            OwnerAttentionPolicy.approvalWaits(status: $0.status, agentOwned: $0.isAgentsOwnDecision)
        }
        let joined = held.approvals != nil && held.failures[.approvals] == nil && held.failures[.inbox] == nil
        var owed = Owed()
        var asks: [String: Experience] = [:], questions: [String: [Experience]] = [:], loose: [Experience] = [], gone: [Experience] = []
        for ask in held.matters where ask.outcome == nil && DeskNeedsUser.isOpen(ask) {
            if held.pairedElsewhere, ask.face?.artifacts.contains(where: { $0.source == Matter.phones }) == true { continue }
            if let id = ask.evidence.first(where: { $0.source == Matter.approvals })?.id {
                if let approval = filed[id] {
                    asks[id] = ask
                    if joined, approval.status != ApprovalRecord.State.pending.rawValue { owed.cards[id] = approval.status }
                } else if joined { gone.append(ask) } else { loose.append(ask) }
            } else if ask.face?.from == "needs_user", let item = ask.evidence.first(where: { $0.source == "desk" })?.id {
                questions[item, default: []].append(ask)
            } else { loose.append(ask) }
        }
        if joined { for approval in pending where asks[approval.id] == nil { owed.cards[approval.id] = approval.status } }

        var found: [WaitingMatter] = [], mirrored: [String: Set<String>] = [:]
        for item in held.desk where OwnerAttentionPolicy.waitsOnOwner(item, dataRoot: dataRoot) ?? (questions[item.handle] != nil) {
            let asked = questions[item.handle] ?? []
            if let approval = mirror(of: item, in: pending, filed: held.approvals ?? []) {
                mirrored[approval.id, default: []].formUnion([item.handle] + asked.map(\.id))
                continue
            }
            if let answer = asked.isEmpty ? nil : mirror(of: item, in: held.approvals ?? [], filed: held.approvals ?? [], settledSince: asked.map(\.at).max()) {
                for question in asked { owed.questions[question.id] = answer.id }
                continue
            }
            if held.answered.contains(item.handle) { continue }
            let row = WorkOverviewRead.row(waiting: item)
            let own = asked.compactMap { NativeAgentEngine.inboxAnswers(for: $0) }.first ?? answers(item)
            let asks = item.blockedReason == nil ? "" : TodayWords.line(row.detail)
            let about = asks.isEmpty ? row.detail : asks == row.detail ? row.title : row.detail + "\n\n" + row.title
            found.append(.init(kind: .desk, ref: item.handle, title: asks.isEmpty ? row.title : asks, line: TodayWords.line(about), detail: about,
                               state: row.state, location: row.location, since: row.updatedAt, symbol: asked.first?.face?.row?.symbol,
                               open: "page:desk/" + item.handle, card: asked.first?.id, actions: own,
                               sources: distinct((item.step?.peers ?? []) + (item.step?.elevated ?? []) + asked.flatMap { sources($0) }),
                               records: Set(asked.map(\.id))))
        }
        if held.failures[.desk] != nil {
            let known = Set(held.desk.map(\.handle))
            loose += questions.filter { !known.contains($0.key) }.flatMap(\.value)
        }
        for job in held.jobs where WorkOverviewRead.needsUser(job) {
            if let card = job.request?.card, filed[card] != nil { mirrored[card, default: []].insert(job.id); continue }
            if let request = job.request, let card = request.card, request.resumes != nil, held.failures[.inbox] == nil {
                mirrored["interaction:" + card, default: []].insert(job.id)
                continue
            }
            let row = WorkOverviewRead.row(for: job)
            found.append(.init(kind: .execution, ref: job.id, title: row.title, line: TodayWords.line(row.summary), detail: row.detail, state: row.state,
                               location: row.location, since: row.updatedAt, open: "page:desk/execution:" + job.id,
                               sources: WorkOverviewRead.sources(for: job)))
        }
        found += pending.map { approval in
            let ask = asks[approval.id]
            return matter(.approval, approval.decisionExperience(dataRoot: dataRoot), state: "Decision needed",
                          since: approval.lastRequestedAt ?? approval.createdAt, open: "approval:" + approval.id, card: ask?.id,
                          session: conversation(of: ask, approval: approval), actions: ask.flatMap { NativeAgentEngine.inboxAnswers(for: $0) } ?? [],
                          sources: sources(of: approval), records: mirrored[approval.id] ?? [])
        }
        let jobs = Dictionary(held.jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func told(_ ask: Experience) -> [String] {
            distinct(sources(ask) + ask.evidence.filter { $0.source == Matter.delegations }.compactMap { jobs[$0.id] }
                .flatMap { WorkOverviewRead.sources(for: $0) })
        }
        let byGrant = Dictionary(grouping: loose) { ask in ask.face?.artifacts.first { $0.source == Matter.grants }?.id ?? ask.id }
        found += byGrant.values.compactMap { askings -> WaitingMatter? in
            guard let ask = askings.max(by: { ($0.at, $0.id) < ($1.at, $1.id) }) else { return nil }
            return matter(.inbox, ask, state: "Needs you", since: ask.at, open: "card:" + ask.id, card: ask.id,
                          session: conversation(of: ask), actions: NativeAgentEngine.inboxAnswers(for: ask) ?? [],
                          sources: distinct(askings.flatMap(told)),
                          records: askings.reduce(into: Set(askings.map(\.id))) { $0.formUnion(mirrored[$1.id] ?? []) })
        }
        found += gone.map { ask in
            matter(.inbox, ask, first: goneLine, state: "Its request is gone", since: ask.at, open: "card:" + ask.id, card: ask.id,
                   session: nil, actions: [.init(id: "dismiss", label: "Let it go", role: .destructive, call: .init("inbox.dismiss",
                        ["id": .string(ask.id), "reason": .string("the request it stood for is gone")]))], sources: told(ask))
        }
        let carded = Set(loose.flatMap { $0.face?.artifacts ?? [] }.filter { $0.source == Matter.phones }.map(\.id))
        found += held.phones.filter { !held.pairedElsewhere && $0.status == .pending && !carded.contains($0.id) }.map { phone in
            WaitingMatter(kind: .phone, ref: phone.id, title: "An iPhone is waiting for you to choose Pair.", line: "Code: " + phone.code,
                          detail: "Code: " + phone.code, state: "Needs you", since: "", symbol: "iphone", open: "page:pairing")
        }
        found += held.presences.filter { here in
            here.standing == .waiting && here.launcher == nil && !here.commissioned(held.jobs)
        }.map { matter($0) }
        return (found.sorted { $0.since == $1.since ? $0.id < $1.id : $0.since > $1.since }, owed)
    }

    private static func matter(_ here: Presence) -> WaitingMatter {
        let place = here.folder.map { URL(fileURLWithPath: $0).lastPathComponent }
        let session = here.title.map { "\"" + $0 + "\"" }
        let asked = here.question ?? "It doesn't say what for."
        let answer = "Answer it in " + here.name + ([session.map { ", in " + $0 }, place.map { ", in the folder " + $0 }].compactMap { $0 }.joined()) + "."
        return .init(kind: .agent, ref: here.agent + ":" + here.session, title: here.name + " is waiting on you",
                     line: TodayWords.line(WorkOverviewRead.safe(asked)), detail: WorkOverviewRead.safe(asked) + "\n\n" + answer,
                     state: "Answer in " + here.name, location: place, since: here.since.map(NativeTimestampFormat.fractionalZulu) ?? "",
                     open: nil, sources: [here.agent])
    }

    private static let goneLine = "The request behind this is gone from my records, so it can't be approved or declined any more."

    private static func matter(_ kind: WaitingMatter.Kind, _ ask: Experience, first: String? = nil, state: String, since: String,
                               open: String, card: String?, session: String?, actions: [PartFace.Action], sources: [String],
                               records: Set<String> = []) -> WaitingMatter {
        let words = ([first].compactMap { $0 } + NativeAgentEngine.inboxWords(ask)).joined(separator: "\n\n")
        let line = first ?? ask.face?.row?.detail.flatMap { $0.isEmpty ? nil : $0 } ?? words
        return .init(kind: kind, ref: ask.id, title: ask.face?.row?.title ?? "This item can't be shown.",
                     line: TodayWords.line(WorkOverviewRead.safe(line)), detail: words, state: state, since: since,
                     symbol: ask.face?.row?.symbol, open: open, card: card, session: session, actions: actions, sources: sources, records: records)
    }

    private static func mirror(of item: DeskItem, in approvals: [ApprovalRecord], filed: [ApprovalRecord],
                               settledSince asked: String? = nil) -> ApprovalRecord? {
        let request = (item.blockedReason ?? item.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return nil }
        let named = Set(item.refs.compactMap { ref -> String? in
            if case .approval(let id, _) = ref.kind { return ApprovalInbox.standing(id, in: filed)?.id ?? id }
            return nil
        })
        return approvals.first { approval in
            guard named.contains(approval.id), request == approval.reason.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            guard let asked else { return true }
            guard let settled = approval.resolvedAt.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst),
                  let began = NativeTimestampFormat.parseISO8601FractionalFirst(asked) else { return false }
            return settled >= began
        }
    }

    private static func answers(_ item: DeskItem) -> [PartFace.Action] {
        let labels = ["reply": "Reply", "close": "Already handled"]
        return NativeAgentEngine.deskItemActions(item).compactMap { action in
            labels[action.id].map { .init(id: action.id, label: $0, role: action.role, doors: action.doors, call: action.call, open: action.open) }
        }
    }

    private static func distinct(_ names: [String]) -> [String] { Set(names).sorted() }

    static func sources(_ ask: Experience) -> [String] {
        (ask.steeredBy ?? []).filter { $0 != "unrecorded" && $0 != PeerDataTaint.unrecorded }
    }

    private static func sources(of approval: ApprovalRecord) -> [String] {
        let payload = approval.payload.objectValue ?? [:], peer = payload["peer"]?.objectValue ?? [:]
        let steering = ["sources", "elevated"].flatMap { peer[$0]?.arrayValue ?? [] }.compactMap(\.stringValue)
        return distinct(steering + (payload["peer_id"]?.stringValue.map { ["peer:" + $0] } ?? []))
    }

    public static func conversation(of ask: Experience?, approval: ApprovalRecord? = nil) -> String? {
        if let raised = ask?.evidence.first(where: { $0.source.hasPrefix(Matter.conversations) }) {
            return String(raised.source.dropFirst(Matter.conversations.count))
        }
        for owed in ask?.owes.values.filter({ $0.phase == .accepted }) ?? [] {
            if case .conversation(let session)? = Door(address: owed.to) { return session }
        }
        return (try? approval?.personOrigin)?.session
    }
}
