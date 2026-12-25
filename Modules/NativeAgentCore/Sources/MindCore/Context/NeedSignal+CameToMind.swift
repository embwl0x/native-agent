// Blueprint: | `NeedSignal+CameToMind.swift` | Moment query projection preserving held turn authorization and coverage |

extension NeedSignal {
    func moment(_ text: String, embedding: ContextQueryEmbeddingValue, limit: Int? = nil) -> NeedSignal {
        NeedSignal(
            message: text,
            surface: surface,
            origin: origin,
            authorization: authorization,
            sessionID: sessionID,
            memoryReachability: memoryReachability,
            precoveredSourceIDs: precoveredSourceIDs,
            deletedAtomIDs: deletedAtomIDs,
            tombstonedAtomIDs: tombstonedAtomIDs,
            staleRuntimeAtomIDs: staleRuntimeAtomIDs,
            secretBearingAtomIDs: secretBearingAtomIDs,
            queryReadings: embedding.readings,
            participantNames: embedding.participants,
            queryEmbeddingModelFingerprint: embedding.modelFingerprint,
            queryEmbeddingModelID: embedding.modelID,
            availableGenerationID: availableGenerationID,
            characterBudget: characterBudget,
            mandatoryCharacterBudget: mandatoryCharacterBudget,
            memoryAtomRowLimit: limit
        )
    }
}
