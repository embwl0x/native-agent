import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `WorkConversation.swift` | A piece of work's own conversation: its identity, its opening on the one exchange that asked for it, and who its answer is owed to |

package enum WorkConversation {
    private static let prefix = DeskItem.workPrefix

    struct Wake: NativeAgentCore.TurnPart, Sendable {
        static let unset: Wake? = nil
        let item: DeskItem
        let kind: Happening.Kind
        let trigger: DeskStep.CausalWait.Trigger?
        let pursuitReturn: Happening?
        let repeatingRead: Bool
        let subject: String

        var met: String? {
            guard trigger != nil, let wait = item.step?.causalWait else { return nil }
            return MyQueue.causalPrefix(item.handle, wait)
        }
    }

    package static func id(_ handle: String) -> String { prefix + handle }

    package static func handle(_ session: String?) -> String? {
        guard let session, session.hasPrefix(prefix + "desk_") else { return nil }
        return String(session.dropFirst(prefix.count))
    }

    package static func identity(_ handle: String) -> String { "carry." + handle }

    static func gave(_ job: AgentJob, in session: String?) -> Bool {
        guard let session, !session.isEmpty else { return false }
        return job.commission.session == session || job.desk != nil && job.desk == handle(session)
    }

    package static func isOpen(_ handle: String, dataRoot: URL) -> Bool {
        SessionConversation.kind(id(handle), dataRoot: dataRoot, includingArchived: true) != nil
    }

    static func home(_ handle: String, asked session: String?, dataRoot: URL) async throws -> String? {
        guard isOpen(handle, dataRoot: dataRoot) else { return nil }
        if let session, try SessionConversation.checkedKind(session, dataRoot: dataRoot)?.isPersonConversation == true {
            let item = try await DeskStore(dataRoot: dataRoot).liveState().items.first { $0.handle == handle }
            guard answerRoute(item, at: Date(), dataRoot: dataRoot)?.session == session else { return nil }
        }
        return id(handle)
    }

    static func opened(_ handles: [String], dataRoot: URL) -> [String: String] {
        guard let rooms = try? SessionConversation(dataRoot: dataRoot) else { return [:] }
        return Dictionary(handles.filter { rooms.kind(id($0)) != nil }.map { ($0, id($0)) }, uniquingKeysWith: { first, _ in first })
    }

    static func answerRoute(_ item: DeskItem?, at now: Date, dataRoot: URL) -> (session: String, route: TurnEnvelope)? {
        guard let item, !item.status.isTerminal, let step = item.step, step.owedToPerson, !step.quietReport, !MyQueueReady.held(item, at: now),
              let session = step.session, SessionConversation.kind(session, dataRoot: dataRoot)?.isPersonConversation == true,
              let route = TurnEnvelope.fromPersistedMetadata(step.replyRoute) else { return nil }
        return (session, route)
    }

    @discardableResult
    static func open(_ item: DeskItem, dataRoot: URL) async throws -> String {
        let session = id(item.handle)
        if try SessionConversation.checkedKind(session, dataRoot: dataRoot, includingArchived: true) == nil {
            let opening = try await opening(item.step, for: session, dataRoot: dataRoot)
            let words = (item.step?.title(dataRoot: dataRoot)).trimmedNonEmpty ?? item.plainTitle
            try await SessionConversation.declare(session, kind: .builder, title: String(words.prefix(80)),
                source: ChatThreadKind.transcriptSource(surface: "chat"), dataRoot: dataRoot, workOpening: opening)
        }
        return session
    }

    private static func opening(_ step: DeskStep?, for room: String, dataRoot: URL) async throws -> ChatSession.WorkOpening? {
        guard let session = step?.session, session != room, NativeAgentChatSessionID.normalizedPathComponent(session) == session,
              let run = step?.run, !run.isEmpty else { return nil }
        let path = DataRootPaths.liveTranscript(session, in: dataRoot)
        let rows = try await StandingTranscripts.now(session, at: path).value?.replay.messages ?? []
        let exchanges = ExchangeRuns(rows), exchange = exchanges.of(run, in: session)
        let asked = rows.filter { !$0.isCard && exchanges.exchange($0) == exchange }
        let first = asked.first { $0.role == "user" } ?? asked.first { $0.role == "assistant" && !$0.replayShape.isTool }
        return .init(session: session, run: exchange, message: first?.savedMessageID)
    }

    static func opening(in room: String, saved: StandingTranscript?, allowed: Bool, dataRoot: URL) async throws
        -> (link: ChatSession.WorkOpening?, issue: String?) {
        let unavailable = "I can’t identify the exchange that started this work."
        do {
            let row = try SessionConversation.checkedRow(room, dataRoot: dataRoot)
            let link = try row?["workOpening"]?.decoded(as: ChatSession.WorkOpening.self)
            let copy = link == nil ? saved?.lines.lazy.compactMap(\.message).first { $0.row.line.isWorkCopy } : nil
            guard link != nil || copy != nil else { return (nil, nil) }
            guard allowed else { return (nil, "I can’t bring the original exchange into this turn.") }
            if let link { return (link, nil) }
            guard let copy, let id = ContactThread.Line.original(copy.savedMessageID), !id.isEmpty,
                  let run = ContactThread.Line.original(copy.savedRunID), !run.isEmpty else { return (nil, unavailable) }
            let found = try await ChatHistoryIndex.shared(dataRoot: dataRoot).messageTurn(.init(id, session: nil), exact: true)
            guard found.issue == nil, found.message == id, let source = found.session else { return (nil, unavailable) }
            return (.init(session: source, run: run, message: id), nil)
        } catch is CancellationError { throw CancellationError() }
        catch { return (nil, "I couldn’t read the link to the original exchange.") }
    }
}
