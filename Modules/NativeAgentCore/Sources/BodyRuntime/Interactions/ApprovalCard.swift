import PersistenceCore
// Blueprint: | `ApprovalCard.swift` | `ApprovalCard`: one card that asks the user, as the actions that raise, answer or decline it say it and take it |

public struct ApprovalCard: DoorThing {
    public static let kind = "approval"
    public static let identity = "interaction_id"

    public let interactionID: String
    public let cardState: String
    public let detail: String?
    public let title: String?
    public let why: String?
    public let primary: String?
    public let secondary: String?
    public let takes: [String]?
    public let outcome: String?
    public let outcomeMeta: String?
    public let canRetry: Bool?
    public let revision: Int?

    public init(interactionID: String, cardState: String, detail: String?) {
        self.interactionID = interactionID
        self.cardState = cardState
        self.detail = detail
        title = nil; why = nil; primary = nil; secondary = nil; takes = nil
        outcome = nil; outcomeMeta = nil; canRetry = nil; revision = nil
    }

    init(_ interaction: InlineInteraction, card: InlineCardModel, detail: String?) {
        interactionID = interaction.id
        cardState = card.state.rawValue
        self.detail = detail
        title = card.title
        why = card.why
        primary = card.primaryLabel
        secondary = card.secondaryLabel
        takes = card.takes
        outcome = card.outcome
        outcomeMeta = card.outcomeMeta
        canRetry = card.canRetry
        revision = interaction.revision
    }
}

struct AlreadyAllowed: DoorAnswer {
    let summary: String
    let alreadyDone: Bool
    let automation: [JSONValue]?

    init(_ summary: String, automation: [JSONValue]? = nil) {
        self.summary = summary
        alreadyDone = true
        self.automation = automation
    }
}
