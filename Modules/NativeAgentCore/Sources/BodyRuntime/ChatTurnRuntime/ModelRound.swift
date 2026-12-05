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
    var associationBodies: Set<ContextAtomID> = []
    var deliveredReminders: [TurnStem.Reminder] = []
    var closeClass: String?
    var closeOutcome: String?
    /// The turn already said something visible, to anyone, and the round before this one landed every call with nothing waiting: an empty answer here is the turn ending.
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
