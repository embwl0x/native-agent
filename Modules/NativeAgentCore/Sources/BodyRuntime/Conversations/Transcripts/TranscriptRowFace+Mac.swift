import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `TranscriptRowFace+Mac.swift` | A saved row's face for the Mac and the phone: whose it is and its words, or what a step left changed |

extension ChatMessage: TranscriptRow {}

extension TranscriptRowFace {
    public static func read(_ message: ChatMessage, sendWord: (String) -> String? = { _ in nil }, deskTitle: (String) -> String? = { _ in nil }) -> TranscriptRowFace {
        let role = message.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let metadata = message.metadata
        if role == "tool" {
            var face = TranscriptRowFace(seat: .left)
            if metadata?.isPendingApproval == true {
                face.asks = true
                return face
            }
            let changes = TranscriptChanges.read(metadata, sendWord: sendWord, deskTitle: deskTitle)
            if !changes.isEmpty { face.changes = changes }
            return face
        }
        let words = TranscriptSearch.visibleText(of: message)
        var face = TranscriptRowFace(seat: .left, words: words == message.content ? nil : words)
        guard role == "user" else { return face }
        let bridged = ChatShellConversationRow.isBridgeRouted(metadata?.origin)
        if bridged, ChatShellEnvelope.isEnvelope(message.content, envelope: metadata?.envelope) {
            face.seat = .envelope
            return face
        }
        if ContactThread.Line.original(message.id) != nil {
            face.quiet = true
            face.label = "Original request"
            return face
        }
        let isPeer = ["agent-bridge", "bot"].contains(metadata?.origin?.surface?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "")
        let bridgeTag = bridged && !isPeer ? ChatShellConversationRow.bridgeAgentTag(message.content) : nil
        let provenance = bridgeTag == nil
            ? MacChatMessageProvenance.make(role: message.role, source: message.source, envelope: metadata?.envelope) : nil
        if bridgeTag == nil, !isPeer {
            face.seat = .right
            face.tag = provenance.map { Tag(symbol: $0.symbol, label: $0.label, automated: $0.isAutomated) }
        } else {
            face.quiet = true
            face.label = bridgeTag ?? provenance?.label
        }
        return face
    }
}
