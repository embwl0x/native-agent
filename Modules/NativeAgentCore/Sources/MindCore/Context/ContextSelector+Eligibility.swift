import Foundation
// Blueprint: | `ContextSelector+Eligibility.swift` | Shared context admission predicates for selection and expansion; with no moment given, what stands whatever the hour |

extension ContextSelector {
    static func commonEligibilityFailure(
        for atom: ContextStoredAtom, generationID: Int64,
        source: ContextStoredSource, need: NeedSignal, now: Date?
    ) -> (reason: ContextEligibilityReason, expansionError: ContextExpansionError)? {
        let id = atom.draft.id, sourceID = source.descriptor.id
        guard atom.validFromGeneration <= generationID,
              atom.validToGeneration.map({ $0 >= generationID }) ?? true else {
            return (.generationMismatch, .atomGenerationMismatch(id))
        }
        guard source.validFromGeneration <= generationID,
              source.validToGeneration.map({ $0 >= generationID }) ?? true else {
            return (.generationMismatch, .sourceGenerationMismatch(sourceID))
        }
        if need.deletedAtomIDs.contains(id) { return (.deleted, .deleted(id)) }
        if need.tombstonedAtomIDs.contains(id) { return (.tombstoned, .tombstoned(id)) }
        if source.health == .removed { return (.sourceRemoved, .sourceRemoved(sourceID)) }
        if source.health == .degraded { return (.sourceUnavailable, .sourceUnavailable(sourceID)) }
        if !need.authorization.allowedOrigins.contains(need.origin) { return (.originDenied, .originDenied(need.origin)) }
        if !need.authorization.allowedSourceIDs.contains(sourceID) { return (.permissionDenied, .sourcePermissionDenied(sourceID)) }
        if let allowed = need.authorization.allowedAtomIDs, !allowed.contains(id) { return (.permissionDenied, .atomPermissionDenied(id)) }
        if !source.descriptor.permittedSurfaces.contains(need.surface) {
            return (.surfaceDenied, .sourceSurfaceDenied(source: sourceID, surface: need.surface))
        }
        if !atom.draft.permittedSurfaces.contains(need.surface) { return (.surfaceDenied, .atomSurfaceDenied(atom: id, surface: need.surface)) }
        if !need.authorization.allowedPrivacy.contains(source.descriptor.privacy) {
            return (.privacyDenied, .sourcePrivacyDenied(source: sourceID, privacy: source.descriptor.privacy))
        }
        if !need.authorization.allowedPrivacy.contains(atom.draft.privacy) {
            return (.privacyDenied, .atomPrivacyDenied(atom: id, privacy: atom.draft.privacy))
        }
        if atom.draft.injectionPolicy == .neverInject { return (.neverInject, .atomNotExpandable(policy: .neverInject)) }
        if source.descriptor.injectionPolicy == .neverInject { return (.neverInject, .sourceInjectionDenied(sourceID)) }
        if let now, let startsAt = atom.draft.freshness.startsAt, startsAt > now { return (.notYetValid, .notYetValid(id)) }
        if let now, atom.draft.freshness.isExpired(at: now) { return (.expired, .expired(id)) }
        if need.staleRuntimeAtomIDs.contains(id) { return (.staleRuntime, .staleRuntime(id)) }
        if need.secretBearingAtomIDs.contains(id) { return (.secretBearing, .secretBearing(id)) }
        return nil
    }
}
