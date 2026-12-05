import MindCore
// Blueprint: | `ContextCompiledProjectionProvider+Verification.swift` | Verify prepared atoms against canonical sources and surfaces |

extension ContextCompiledProjectionProvider {
    func verifyPrepared(_ chosen: [ContextStoredAtom], in generation: ContextStoredGeneration,
                        surface: ContextSurface, surfaces: Set<ContextSurface>,
                        read: (Set<ContextSourceID>) async throws -> ([ContextCompiledSource], [ContextSourceID: String]),
                        failureReason: (Error) -> String) async -> ContextTurnExclusion {
        let atoms = chosen.filter { atom in
            generation.sources(id: atom.draft.sourceID).contains { $0.descriptor.owner == projectionIdentifier }
        }
        guard !atoms.isEmpty else { return ContextTurnExclusion() }
        let ids = Set(atoms.map(\.draft.sourceID))
        do {
            let (sources, failures) = try await read(ids)
            let hashes = Dictionary(sources.map { ($0.descriptor.id, $0.sourceHash) },
                                    uniquingKeysWith: { first, _ in first })
            return ContextTurnExclusion(atomIDs: Set(atoms.filter {
                !surfaces.contains(surface) || hashes[$0.draft.sourceID] != $0.draft.sourceHash
            }.map(\.draft.id)), unverified: failures.compactMap { id, reason in
                ids.contains(id) ? ContextDegradedSourceNotice(sourceID: id, reason: reason) : nil
            })
        } catch {
            return ContextTurnExclusion(atomIDs: Set(atoms.map(\.draft.id)), unverified:
                ids.map { ContextDegradedSourceNotice(sourceID: $0, reason: failureReason(error)) })
        }
    }
}
