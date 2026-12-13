import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+Research.swift` | `CognitiveSubstrate`: workspace intervention and frozen Observatory reads |

extension CognitiveSubstrate {
    static let ablationArtifactKind = "ablation"

    public func setAblation(_ key: String, enabled: Bool) async throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        repeat {
            await waitForLifecycleHold()
            await waitForMaintenanceTransition()
        } while restoreInFlight || forgettingInFlight
        guard configuration.persistenceEnabled else { throw CognitivePersistenceError.storeUnavailable }
        guard !persistenceHealth.writesBlocked else {
            throw CognitivePersistenceError.writesBlocked(status: persistenceHealth.status, detail: persistenceHealth.failureDetail)
        }
        guard (ablations[trimmed] != false) != enabled else { return }
        beginMaintenanceTransition()
        defer { endMaintenanceTransition() }
        var updated = ablations
        updated[trimmed] = enabled
        try await persistArtifactChecked(epoch: mindEpoch, kind: Self.ablationArtifactKind,
            id: stableArtifactID(Self.ablationArtifactKind), status: "current", score: 0, payload: Self.ablationPayload(updated))
        ablations = updated
        if trimmed == "workspace" { publishAttentionProjection(at: dependencies.now()) }
    }

    static func ablationPayload(_ settings: [String: Bool]) -> JSONValue {
        .object(settings.mapValues(JSONValue.bool))
    }

    static func decodeAblations(_ payload: JSONValue) -> [String: Bool]? {
        guard case .object(let fields) = payload else { return nil }
        var settings: [String: Bool] = [:]
        for (key, field) in fields {
            guard !key.isEmpty, case .bool(let enabled) = field else { return nil }
            settings[key] = enabled
        }
        return settings
    }

    public func observatorySnapshot(from read: CognitiveFrozenRead) -> CognitiveObservatorySnapshot {
        let now = read.fixedAt
        let currentAffect = read.affect
        guard read.configuration.enabled else {
            return CognitiveObservatorySnapshot(
                generatedAt: now,
                nodeCount: 0,
                workspaceCount: 0,
                episodeCount: 0,
                reflectionCount: 0,
                affect: currentAffect,
                ablations: read.ablations
            )
        }
        let nodeCount = read.snapshot.nodes.count
        let workspaceCount = read.workspace.items.count
        return CognitiveObservatorySnapshot(
            generatedAt: now,
            nodeCount: nodeCount,
            workspaceCount: workspaceCount,
            episodeCount: read.episodeCount,
            reflectionCount: read.reflectionCount,
            affect: currentAffect,
            ablations: read.ablations
        )
    }

}
