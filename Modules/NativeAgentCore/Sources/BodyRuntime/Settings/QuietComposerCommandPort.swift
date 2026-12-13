// Blueprint: | `QuietComposerCommandPort.swift` | Mounted chat composer command interface |

@MainActor
public protocol QuietComposerCommandPort: QuietChatSessionCommandPort {
    associatedtype ComposerModel: QuietComposerModel
    associatedtype ComposerEffort: QuietComposerEffort
    var chatPersona: String { get set }
    var chatReasoningEffort: String { get set }
    var chatFastMode: Bool { get set }
    var isSavingChatBrain: Bool { get }
    var quietComposerProviderGroups: [(id: String, provider: String, models: [ComposerModel])] { get }
    var quietComposerEfforts: [ComposerEffort] { get }
    var quietComposerSupportsFast: Bool { get }
    func quietComposerPresentation(verb: String) async -> QuietComposerOutcome
    func selectQuietComposerModel(_ model: ComposerModel, provider: String) -> Task<String?, Never>?
    func saveQuietChatBrain() async -> (succeeded: Bool, agentMessage: String, reasoningEffort: String)
    func startQuietSpeech(_ text: String) async -> String?
    func writeQuietScratch(key: String, value: String, sessionId: String) async -> (succeeded: Bool, agentMessage: String)
}
