import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `WorkPieceRow.swift` | The one row of a piece of work in the conversation that asked for it: its live view, laid under the reply that took it on, once |

extension NativeAgentEngine {
    @concurrent func layWorkRow(_ item: DeskItem) async throws {
        guard item.takesRounds, let step = item.step, step.owedToPerson, let session = step.session, let run = step.run, session != item.workSession,
              NativeAgentChatSessionID.normalizedPathComponent(session) == session,
              try SessionConversation.checkedKind(session, dataRoot: dataRoot)?.isPersonConversation == true else { return }
        let path = dataRoot.appendingPathComponent("chat/messages/\(session).jsonl")
        let pane = "work-" + item.handle.replacingOccurrences(of: "_", with: "-")
        let rows = try await StandingTranscripts.saved(at: path).rows
        guard !rows.contains(where: { $0.row.views.contains { $0.pane == pane } }), Self.replyRow(of: run, in: rows) != nil else { return }
        var turn = Turn(dataRoot: dataRoot, session: session)
        turn.shownViews = ShownViews(turn: turn.id)
        _ = try await panes.show(session: session, id: pane, title: item.plainTitle, face: nil, code: nil, reads: nil, keys: nil,
            of: .string("page:desk/" + Self.workItem + item.handle), until: .done, turn: turn,
            door: { [tools] call in try await tools.pageReply(call, envelope: .native("background:page-read")) }, stood: true, checkPresentation: {})
        let shown = turn.shownViews?.take(session: session) ?? []
        guard !shown.isEmpty else { return }
        let views = shown.map(\.view).map { view -> JSONValue in
            .object(["pane": .string(view.pane), "showing": .string(view.showing), "title": .string(view.title)])
        }
        let laid: Result<Bool, any Error>
        do {
            laid = .success(try await DurableFiles.withFileLock(path) { () async throws -> Bool in
                let saved = try await StandingTranscripts.saved(at: path)
                guard let row = Self.replyRow(of: run, in: saved.rows) else { return false }
                try await saved.note(over: row) { fields in
                    var metadata = fields["metadata"]?.objectValue ?? [:]
                    metadata["views"] = .array((metadata["views"]?.arrayValue ?? []) + views)
                    fields["metadata"] = .object(metadata)
                }
                return true
            })
        } catch { laid = .failure(error) }
        guard case .success(true) = laid else {
            await settle { for view in shown { await view.end() } }
            _ = try laid.get()
            return
        }
        await ApprovalChatCards.publishTranscriptChanges(sessionID: session, dataRoot: dataRoot)
    }

    private static func replyRow(of run: String, in rows: [HistoryChatMessage]) -> HistoryChatMessage? {
        let exchanges = ExchangeRuns(rows), exchange = exchanges.of(run, in: rows.first?.session)
        return rows.last { exchanges.exchange($0) == exchange && !$0.isCard && ["assistant", "tool"].contains($0.role) }
    }
}
