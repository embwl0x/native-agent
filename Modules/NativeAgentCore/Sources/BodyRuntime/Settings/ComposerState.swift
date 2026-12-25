import PersistenceCore
// Blueprint: | `ComposerState.swift` | `ComposerState`: a conversation's message box as the window holds it, answered by every action that works it; `ComposerReading` says it or why it could not be read |

public struct ComposerState: DoorAnswer {
    public let sessionID: String
    public var detail: String?
    public var changed: Bool?
    public let draft: String
    public let draftCharacters: Int
    public let attachments: [String]
    public let busy: Bool
    public let onScreen: Bool
    public let openCard: String?
    public let provider: String
    public let model: String
    public let modelWord: String
    public let think: String
    public let thinkWord: String
    public let thinkChoices: [String]
    public let fast: Bool
    public let trustWord: String
    public let persona: String
    public let contextPercent: Int?
    public let contextUsedTokens: Int?
    public let contextBudgetTokens: Int?
    public let contextMeasurementSource: String?
    public let paneRows: [String]

    public init(sessionID: String, draft: String, attachments: [String], busy: Bool, onScreen: Bool, openCard: String?, provider: String,
                model: String, modelWord: String, think: String, thinkWord: String, thinkChoices: [String], fast: Bool, trustWord: String,
                persona: String, contextPercent: Int?, contextUsedTokens: Int?, contextBudgetTokens: Int?, contextMeasurementSource: String?,
                paneRows: [String]) {
        self.sessionID = sessionID
        self.draft = draft
        draftCharacters = draft.count
        self.attachments = attachments
        self.busy = busy
        self.onScreen = onScreen
        self.openCard = openCard
        self.provider = provider
        self.model = model
        self.modelWord = modelWord
        self.think = think
        self.thinkWord = thinkWord
        self.thinkChoices = thinkChoices
        self.fast = fast
        self.trustWord = trustWord
        self.persona = persona
        self.contextPercent = contextPercent
        self.contextUsedTokens = contextUsedTokens
        self.contextBudgetTokens = contextBudgetTokens
        self.contextMeasurementSource = contextMeasurementSource
        self.paneRows = paneRows
    }
}

public enum ComposerReading: Sendable {
    case state(ComposerState)
    case refused([String: JSONValue])
}
