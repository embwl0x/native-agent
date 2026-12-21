import NativeAgentCore
import MacNerves
import MindCore
import Synchronization
// Blueprint: | `ModelRound.swift` | Adapt provider movement to the model round kernel's stream |

final class ModelRound: ModelRoundKernel.Stream {
    var iterEmittedProse = ""
    var streamedCalls: [ParsedToolCall] = []
    var emitted = false
    var toolBoundaryReason: LLMToolBoundaryReason?
    var arrivalCut = false
    var workShown: [AgentScreen.WorkRow] = []
    var elsewhere: AgentNowCursor?
    var associationPageReceipts: Set<String> = []
    var deliveredReminders: [TurnStem.Reminder] = []
    var closeClass: String?
    var closeOutcome: AdaptiveMemoryPromoter.ExperienceOutcome?
    var spokeAndLanded = false

    final class ProviderEvents: Sendable {
        let raw = Mutex("")
    }
    let providerEvents = ProviderEvents()
    let roundBaseVisibleText: String

    init(roundBaseVisibleText: String) {
        self.roundBaseVisibleText = roundBaseVisibleText
    }

    func allowsSilence(_ call: LLMCall) -> Bool { call.allowsSilentCompletion || closeClass != nil || spokeAndLanded }
}
