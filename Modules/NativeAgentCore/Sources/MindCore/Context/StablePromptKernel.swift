import Foundation
// Blueprint: | `StablePromptKernel.swift` | Stable prompt kernel identity, contents and fingerprint |

public struct StablePromptKernelKey: Hashable, Comparable, Sendable {
    public let personaID: ContextPersonaID
    public let surfaceVariant: ContextSurfaceVariant
    public let sourceFingerprint: String

    public init(
        personaID: ContextPersonaID,
        surfaceVariant: ContextSurfaceVariant,
        sourceFingerprint: String
    ) throws {
        guard !personaID.rawValue.isEmpty else {
            throw RequiredDocumentMirrorError.emptyPersonaID
        }
        guard !surfaceVariant.rawValue.isEmpty else {
            throw RequiredDocumentMirrorError.emptySurfaceVariant
        }
        guard !sourceFingerprint.isEmpty else {
            throw RequiredDocumentMirrorError.emptySourceFingerprint
        }
        self.personaID = personaID
        self.surfaceVariant = surfaceVariant
        self.sourceFingerprint = sourceFingerprint
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.personaID != rhs.personaID { return lhs.personaID < rhs.personaID }
        if lhs.surfaceVariant != rhs.surfaceVariant { return lhs.surfaceVariant < rhs.surfaceVariant }
        return lhs.sourceFingerprint < rhs.sourceFingerprint
    }
}

/// Pre-rendered stable prompt bytes. Dynamic turn, runtime, and organism state must remain outside this value.
public struct StablePromptKernel: Sendable, Equatable {
    public let key: StablePromptKernelKey
    /// Selection captured by the builder of this published kernel, not the preference observed after asynchronous compilation. Nil means default.
    public let requestedPersonaOverride: String?
    public let renderedPrompt: String
    public let surfaceGuidance: String
    public let includedDocumentIDs: [RequiredDocumentID]

    public init(
        key: StablePromptKernelKey,
        renderedPrompt: String,
        includedDocumentIDs: [RequiredDocumentID],
        requestedPersonaOverride: String? = nil,
        surfaceGuidance: String = ""
    ) throws {
        self.key = key
        self.requestedPersonaOverride = requestedPersonaOverride
        self.renderedPrompt = renderedPrompt
        self.surfaceGuidance = surfaceGuidance
        self.includedDocumentIDs = includedDocumentIDs
    }
}
