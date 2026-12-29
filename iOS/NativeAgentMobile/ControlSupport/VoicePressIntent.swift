import AppIntents
import Foundation
// Blueprint: | `VoicePressIntent.swift` | One press of the voice line from the Action button, a control or the Lock Screen: a Live Activity before the microphone, a second press finishes talking or turns the answer off, and a foreground continuation belongs to the press that asked for it |

@MainActor
enum VoicePress {
    enum Step: Sendable { case press, foreground(after: UUID?) }
    enum Answer: Sendable { case heard, needsApp(after: UUID?), refused(String?) }

    static var perform: (@MainActor (_ step: Step) async -> Answer)?
}

struct VoicePressIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Talk to Your Agent"
    static let description = IntentDescription("Press to talk, again to finish or during the answer to turn voice off.")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @available(iOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor func perform() async throws -> some IntentResult {
        guard let press = VoicePress.perform else { throw VoicePressUnheard() }
        var answer = await press(.press)
        if case .needsApp(let previous) = answer {
            try await continueInForeground(alwaysConfirm: false)
            answer = await press(.foreground(after: previous))
        }
        switch answer {
        case .heard: return .result()
        case .needsApp: throw VoicePressUnheard()
        case .refused(let reason): throw VoicePressUnheard(reason: reason)
        }
    }
}

struct VoicePressUnheard: LocalizedError {
    var reason: String?
    var errorDescription: String? { reason ?? "The microphone did not open. Open NativeAgent to see why." }
}
