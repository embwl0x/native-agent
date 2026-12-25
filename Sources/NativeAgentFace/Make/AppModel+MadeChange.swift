import NativeAgentShared
// Blueprint: | `AppModel+MadeChange.swift` | `AppModel.change`: the change the user asked for in a made piece from the send on, read from what follows that send (`SentMessage.followedAt`): it stands when its turn is over too, for the new version may land after that (`isDue`, the first one past the newest there was at the send), and ends when the send is refused or its turn fails or is stopped |

@MainActor extension AppModel {
    func change(of piece: String) -> AskBarSent? {
        guard let sent = askBar[SentMessage.piecePlace(piece)], !sent.refused, sent.end != .failed, sent.end != .canceled else { return nil }
        return sent.turn != nil || sent.end == nil ? sent : nil
    }

    func following(_ message: SentMessage, in place: String) -> AskBarSent {
        let piece = message.inHand?.madePiece?.reference
        let newest = piece.flatMap { piece in
            face.slot(.makeShelf).value(as: MakeShelfFace.self)?.versions.last { $0.reference == piece }?.handle
        }
        let marked = (message.inHand?.madePiece).map { $0.reference + "/" + $0.version }
        return AskBarSent(session: place, message: message.id, answers: message.inHand?.asked != nil, spot: message.inHand?.spot, markedVersion: marked, newest: newest)
    }
}
