import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+Exports.swift` | An export shown by its name and destination from the user's choice until it ends, then its result or failure in the same notice, whether the export itself or the user's Check brought it; Make pieces and conversations alike |

extension AppModel {
    func exporting<Reply>(_ name: String, to place: String, operation: UUID = UUID(), _ work: @MainActor () async throws -> Reply,
                          ended: (Reply) -> SystemToast?) async throws -> Reply {
        let named = "\u{201C}" + name + "\u{201D}"
        systemToasts.push(SystemToast(kind: .info, text: "Exporting " + named + " to " + place + "\u{2026}", autoDismissAfter: nil, id: operation))
        do {
            let reply = try await work()
            systemToasts.dismiss(operation)
            if let toast = ended(reply) { systemToasts.push(toast) }
            return reply
        } catch {
            let words = switch (error as? WireFailure)?.effects {
            case FaceEffects.none?: named + " was not exported. " + error.localizedDescription
            case .known?: named + ": " + error.localizedDescription
            case .unknown?, nil: "I can’t tell whether " + named + " was exported. " + error.localizedDescription + " Look in " + place
                + " before exporting it again."
            }
            systemToasts.push(SystemToast(kind: .error, text: words, autoDismissAfter: nil, id: operation))
            throw error
        }
    }

    func exportChecked(_ name: String, operation: UUID, _ outcome: FaceActOutcome) -> FaceActOutcome {
        guard !outcome.unresolved else { return outcome }
        if let failure = outcome.failure {
            systemToasts.push(SystemToast(kind: .error, text: "\u{201C}" + name + "\u{201D}: " + failure.localizedDescription,
                                          autoDismissAfter: nil, id: operation))
            return outcome
        }
        systemToasts.push(SystemToast(kind: outcome.effects == .none ? .info : .success, text: outcome.words ?? "Exported.",
                                      autoDismissAfter: 5, id: operation))
        var told = outcome
        told.words = nil
        return told
    }
}
