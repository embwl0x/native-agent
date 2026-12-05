// Blueprint: | `NeedSignal+CameToMind.swift` | Moment query projection preserving held turn authorization and coverage |

extension NeedSignal {
    /// A moment replaces only the query: retain the turn's authorization, rest state, embedding model, what the turn already covers and the
    /// budget its always-carried atoms fit in, so an atom the turn already carries is never demanded a second time. `covering` adds what the
    /// caller knows is covered; `limit` alone bounds what a moment brings.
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
            queryEmbeddingModelFingerprint: embedding.modelFingerprint,
            queryEmbeddingModelID: embedding.modelID,
            availableGenerationID: availableGenerationID,
            characterBudget: characterBudget,
            mandatoryCharacterBudget: mandatoryCharacterBudget,
            memoryAtomRowLimit: limit
        )
    }
}
