import Foundation
// Blueprint: | `SkillBuildRequestPresentation.swift` | `SkillBuildRequestPresentation`: typed outcome of the Face's skill-build draft request |

public enum SkillBuildRequestPresentation {
    public enum DraftOutcome: Equatable, Sendable {
        case draftPrepared
        case existingDraftPreserved
        case awaitingChatSession
    }

    public static func build(activeSessionID: String, existingDraft: String) -> DraftOutcome {
        guard !activeSessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .awaitingChatSession
        }
        return existingDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? .draftPrepared
            : .existingDraftPreserved
    }
}
