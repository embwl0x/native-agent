import AppKit
import NativeAgentShared
// Blueprint: | `RowCarry.swift` | `RowCarry`: one drag of a row by the user's hand from the pane the button went down in to the desktop: past the pane's own glass a ghost shows under the pointer where the row would stand; let go there, or taken out from the row's menu, the body shows what the row is as a view in the conversation, taken out by the user, and its window opens there (`stand`); let go over the pane it came from, Escape and the HUD closing end it with nothing taken; a button found up ends it where the pointer is; one the body refuses says why |

@MainActor
final class RowCarry {
    static let door = FaceTakeOut(lift: { lift($0, $1) }, drop: { release() }, stand: { stand($0, $1, at: nil) })

    private static let grip = NSPoint(x: 40, y: NativeAgentSpacing.md)
    private static let ghost = NSSize(width: 420, height: 160)
    private static var current: RowCarry?

    private let address: String
    private let title: String
    private weak var from: HUDPanel?

    private init(_ address: String, _ title: String, from: HUDPanel?) {
        self.address = address
        self.title = title
        self.from = from
    }

    private var home: Bool {
        from.map { $0.isVisible && $0.paneFrame.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin).contains(NSEvent.mouseLocation) } ?? false
    }

    private static func lift(_ address: String, _ title: String) {
        guard HUDController.shared.isOn, !HUDMotion.locked, !HUDDrag.moving, current == nil else { return }
        current = RowCarry(address, title, from: HUDTouch.shared.pressed)
        follow()
    }

    static func follow() {
        guard let carry = current else { return }
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return release() }
        guard !carry.home else { return HUDGhost.hide() }
        let point = NSEvent.mouseLocation, margin = HUDPanel.margin
        HUDGhost.show(at: NSRect(x: point.x - grip.x - margin, y: point.y + grip.y - ghost.height - margin,
                                 width: ghost.width + 2 * margin, height: ghost.height + 2 * margin))
    }

    private static func release() {
        guard let carry = current else { return }
        let stands = !carry.home
        cancel()
        if stands { stand(carry.address, carry.title, at: NSEvent.mouseLocation) }
    }

    @discardableResult
    static func cancel() -> Bool {
        guard current != nil else { return false }
        current = nil
        HUDGhost.hide()
        return true
    }

    private static func stand(_ address: String, _ title: String, at point: NSPoint?) {
        guard HUDController.shared.isOn, let appModel = HUDController.shared.appModel else { return }
        let session = appModel.activeChatSessionId
        Task {
            do {
                guard case .string(let id) = try FaceWindowReply.value(await appModel.client.act(.takeOut(session: session, address: address, title: title)))
                else { throw PartCallError(code: "unexpected_face_reply", message: "The body did not name the view it took out.") }
                var ask = ViewTakeOut.ask((session, id))
                if let point {
                    ask.x = Double(point.x - grip.x)
                    ask.y = Double(HUDController.primaryTop - point.y - grip.y)
                }
                WorkPaneState.shared.hold(id, in: session)
                _ = await HUDController.shared.framePane(ask)
            } catch { appModel.setFailureStatus(error, action: "take that out") }
        }
    }
}
