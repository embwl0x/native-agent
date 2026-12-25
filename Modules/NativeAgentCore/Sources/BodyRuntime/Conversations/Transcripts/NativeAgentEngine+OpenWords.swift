import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `NativeAgentEngine+OpenWords.swift` | What a conversation shows of its own open things: the row of the thing some words stand for, as its page draws it, and which of its changes the undo still holds, with the user's press that takes back exactly the one it names |

extension NativeAgentEngine {
    @concurrent public func openWords(_ id: String) async throws -> PartFace {
        let reading = await out.out
        guard let item = reading.items.first(where: { $0.id == id }) else {
            if case .unavailable(let failure) = reading.state { throw failure }
            if let notice = reading.notice {
                throw WireFailure(code: "open_words_pending", message: notice, cause: nil, effects: .none)
            }
            throw WireFailure(code: "open_words_settled", message: "This has been settled since. The words no longer stand for anything open.",
                              cause: nil, effects: .none)
        }
        var row: PartFace.Row?
        if item.link.hasPrefix("page:desk/") {
            _ = await pages.refresh(page: "desk")
            row = await pages.snapshots["desk"]?.drawnFace?.allRows.first { $0.id == id }
        }
        return PartFace(sections: [.init(id: "open", style: .list,
            rows: [row ?? .init(id: id, title: item.title, detail: item.stands, open: item.link)])])
    }

    @MainActor public func checkedChanges(_ changes: [TranscriptChange], metadata: ChatMessageMetadata) async -> [TranscriptChange] {
        guard let steps = metadata.undoSteps else { return changes }
        var checked = changes
        for i in checked.indices {
            guard let id = checked[i].receipt, let step = steps.first(where: { $0.id == id && $0.action == checked[i].act }),
                  metadata.undone?[id] == nil || metadata.undone?[id]?.outcome == .unknown else { continue }
            let host = step.action == "setting.set" ? ports.appTools(SecurityCenter(dataRoot: dataRoot), true, self).quietHost() : nil
            let state = await UndoState.read(step, root: dataRoot, host: host)
            checked[i] = state.showing(checked[i], button: true)
        }
        return checked
    }

    @concurrent public func takeBack(_ change: TranscriptChange, in session: String) async throws -> FaceActOutcome {
        guard let receipt = change.receipt else {
            throw WireFailure(code: "take_back_unavailable", message: "This change kept no receipt to take it back by. Nothing changed.",
                              cause: nil, effects: .none)
        }
        let id = change.alternateName == nil ? receipt : receipt + UndoStep.otherName
        return try await tools.personTap(PartFace.Call("undo", ["receipt": .string(id)]), PartFaces.Tap(page: "chat", row: id,
            action: "undo", door: "mac", device: nil, chat: nil, decided: true), in: session)
    }
}
