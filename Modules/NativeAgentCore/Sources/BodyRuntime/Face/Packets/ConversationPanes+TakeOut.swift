import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+TakeOut.swift` | A thing the user takes out of a page by hand (`takeOut`): the conversation's view of that same thing if one is live, else a new one of it by its address, standing out as one the user placed; it stays there past its end, until the user closes it |

extension ConversationPanes {
    public func takeOut(_ address: String, title: String, session: String) async throws -> String {
        do {
            let thing = try await subject(.string(address)).thing
            let showing: Showing
            if let held = panes(in: session).first(where: { $0.showing.state.live && $0.subject?.thing == thing }) { showing = held.showing }
            else {
                let shown = try await show(session: session, id: "", title: title, face: nil, code: nil, reads: nil, keys: nil, of: .string(address),
                                           until: .closed, turn: Turn(root: dataRoot, session: session), door: pageDoor, placed: true,
                                           checkPresentation: {})
                guard let pane = shown.pane else { throw Self.replaced }
                showing = pane.showing
            }
            guard await move(showing, to: .out(host), taken: true) else { throw Self.replaced }
            return showing.pane
        } catch let refused as Refused { throw refused.failure }
    }
}
