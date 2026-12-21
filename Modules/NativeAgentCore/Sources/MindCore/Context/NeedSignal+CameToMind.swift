// Blueprint: | `NeedSignal+CameToMind.swift` | Moment query projection preserving held turn authorization and coverage |

extension NeedSignal {
    func moment(_ text: String, embedding: ContextQueryEmbeddingValue, limit: Int, covering: Set<ContextSourceID> = []) -> NeedSignal {
        NeedSignal(
            message: text,
            surface: surface,
            origin: origin,
            authorization: authorization,
            sessionID: sessionID,
            memoryReachability: memoryReachability,
            servedTurnsAgo: servedTurnsAgo,
            precoveredSourceIDs: precoveredSourceIDs.union(covering),
            deletedAtomIDs: deletedAtomIDs,
            tombstonedAtomIDs: tombstonedAtomIDs,
            staleRuntimeAtomIDs: staleRuntimeAtomIDs,
            secretBearingAtomIDs: secretBearingAtomIDs,
            queryEmbedding: embedding.values,
            alternateQueryEmbedding: embedding.alternateValues,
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
