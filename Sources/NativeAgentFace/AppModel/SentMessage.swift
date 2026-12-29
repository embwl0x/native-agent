import Foundation
import NativeAgentShared
// Blueprint: | `SentMessage.swift` | `SentMessage`: one thing the user sent, with one id, where it was asked from, what the user held as they pressed, what the agent's card showed beside their words then, every place that says what became of it (`followedAt`: that page's ask bar, the question it answers, whose place (`answerPlace`) also keeps the words typed for it, the made piece it asks about (`piecePlace`)), where its spoken words sit, whether it waits here for a body, untold to any (`waits`), and its one outcome; `SentMessageAct`: what can be done with one that did not go; `ComposerReadiness`: whether a composer can send and why not |

struct SentMessage: Equatable, Identifiable, Codable {
    enum Route: Equatable, Codable {
        case conversation
        case contact(String)
        case command(ChatSlashCommandRoute, argument: String)
    }

    enum Standing: Equatable, Codable { case sending, accepted, refused(String), aside }

    var id = UUID().uuidString
    var text: String
    var attachments: [FaceAttachment] = []
    var clips: [String: DictatedSpan] = [:]
    var route = Route.conversation
    var origin: String?
    var askedFrom: String?
    var inHand: InHand?
    var bannerID: UUID?
    var offer: DraftOffer?
    var cardShown: String?
    var viewpoint: MessageViewpoint?
    var submittedAt = Date()
    var standing = Standing.sending
    var whileSelected = false
    var waits: Bool?

    private static let answers = "answer/"
    static func answerPlace(_ question: String) -> String { answers + question }
    static func question(at place: String) -> String? { place.hasPrefix(answers) ? String(place.dropFirst(answers.count)) : nil }

    static func piecePlace(_ reference: String) -> String { "piece/" + reference }

    var followedAt: [String] {
        [askedFrom, inHand?.asked.map(Self.answerPlace), (inHand?.madePiece?.reference).map(Self.piecePlace)].compactMap(\.self)
    }

    func waitsForBody(told: Bool) -> Bool {
        switch route {
        case .conversation: true
        case .contact: !told
        case .command: false
        }
    }

    var isGoing: Bool { standing == .sending || standing == .accepted }

    var isShown: Bool { if case .command = route { !isGoing } else { true } }

    var held: SentMessageHold? {
        switch standing {
        case .sending, .accepted: nil
        case .refused(let reason): SentMessageHold(words: reason, refused: true)
        case .aside: SentMessageHold(words: "Not sent yet.", refused: false)
        }
    }
}

struct SentMessageHold: Equatable {
    let words: String
    let refused: Bool
}

enum SentMessageAct { case sendAgain, edit, remove }

enum ComposerReadiness: Equatable {
    case empty, ready, held(String)

    var reason: String? { if case .held(let reason) = self { reason } else { nil } }
}
