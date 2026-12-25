import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+Asks.swift` | The user's tap on an ask: Send's one hidden card-answer ingress with the tap's identity added (`{pane or page, asked, tell, controls}` and one plain sentence), in the pane's conversation or, from a kept page, the conversation the tapping window has open; refused while a turn runs there |

extension NativeAgentEngine {
    @MainActor func asked(_ call: PartFace.Call, tap: PartFaces.Tap) async throws -> FaceActOutcome {
        guard tap.door == "mac" else {
            throw PartCallError(code: "other_door", message: "An ask is the user's tap on the Mac; nothing was sent.")
        }
        guard let asked = call.args["asked"]?.stringValue, let label = call.args["label"]?.stringValue else { throw ConversationPanes.gone }
        var told: [String: JSONValue] = ["asked": .string(asked), "tell": call.args["tell"].map { JSONValue($0) } ?? .null]
        let session: String
        let sentence: String
        let shelved = PageFaceKey.shelved(tap.page)
        if let parts = PageFaceKey.paneParts(tap.page) {
            session = shelved == nil ? parts.session : try await askedConversation(tap)
            guard let pane = await panes.asking(tap.page) else { throw ConversationPanes.gone }
            told[shelved == nil ? "pane" : "piece"] = .string(pane.pane)
            told["controls"] = .object(pane.controls)
            sentence = shelved.map { "The user tapped \u{201C}\(label)\u{201D} on your piece \($0) in Make, with this conversation open." }
                ?? "The user tapped \u{201C}\(label)\u{201D} on your pane \(pane.pane)."
        } else {
            session = try await askedConversation(tap)
            let face = await pages.shown(page: tap.page)
            told["page"] = .string(tap.page)
            told["controls"] = .object(ConversationPanes.values(face))
            sentence = "The user tapped \u{201C}\(label)\u{201D} on your page \(tap.page), with this conversation open."
        }
        var inHand = tap.inHand
        if inHand?.kind == .view, inHand?.page == nil { inHand?.page = tap.page }
        let held = await self.told(inHand, in: session)
        guard !turns.runtime.busySessions.contains(session) else {
            throw PartCallError(code: "ask_held", message: "The agent is still answering in that conversation; this tap was not sent.")
        }
        let words = sentence + "\n" + ((try? JSONValue.object(told).serialize(pretty: false)) ?? "{}")
        let turn = Turn(dataRoot: dataRoot, session: session).with(\.envelope, .personOnMac("mac_ui:page.ask"))
        guard try await interactions.startTurn(words, session, true, turn, inHand: held) else {
            throw PartCallError(code: "ask_not_started", message: "The tap could not reach the agent just now; nothing was sent.")
        }
        return FaceActOutcome(words: "Sent to the agent.", effects: .known, accepted: true)
    }

    @MainActor func askedConversation(_ tap: PartFaces.Tap) async throws -> String {
        let unopened = PartCallError(code: "conversation_required",
            message: "This speaks in the conversation this window has open; open one, then try again. Nothing was sent.")
        guard let renderer = tap.renderer else { throw unopened }
        let scene: SceneReport
        switch try await faceActs.call(.readScene, renderer: renderer) {
        case .scene(let report): scene = report
        case .failed(let issue), .refused(let issue): throw issue
        case .cancelled: throw CancellationError()
        default: throw FaceWireError.invalidFeedOrder
        }
        guard scene.connection == renderer, scene.mounted, let session = scene.selectedSession, !session.isEmpty,
              try await transcripts.list().contains(where: { $0.id == session }) else { throw unopened }
        return session
    }
}
