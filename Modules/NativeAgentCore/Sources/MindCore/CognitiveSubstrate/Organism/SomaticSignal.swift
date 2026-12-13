import Foundation
import PersistenceCore
// Blueprint: | `SomaticSignal.swift` | Somatic signal kinds, inputs and bounded metadata |

public enum SomaticSignalKind: String, Codable, Sendable, Equatable, CaseIterable {
    case userSpoke
    case assistantSpoke
    case correctionReceived
    case toolStarted
    case toolSucceeded
    case toolFailed
    case toolCancelled
    case providerStarted
    case providerSucceeded
    case providerFailed
    case providerCancelled
    case providerRecovered
    case deskItemCreated
    case deskItemBlocked
    case deskItemClosed
    case deskItemCancelled
    case dreamCompleted
    case remIntegrated
    case iPhoneReachable
    case phoneDeliveryStarted
    case phoneDeliveryReceived
    case phoneDeliveryFailed
    case approvalRequested
    case approvalResolved
    case appWake
    case appSleep
    case horizonRefresh
    case organDeviated
}

public struct SomaticSignal: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: SomaticSignalKind
    public var sourceOrgan: String
    public var occurredAt: Date
    public var intensity: Double
    public var valence: Double?
    public var arousal: Double?
    public var metadata: [String: JSONValue]

    public init(
        id: UUID,
        kind: SomaticSignalKind,
        sourceOrgan: String,
        occurredAt: Date,
        intensity: Double = 0.5,
        valence: Double? = nil,
        arousal: Double? = nil,
        metadata: [String: JSONValue] = [:],
        bounds: OrganismMetadataBounds = .defaults
    ) {
        self.id = id
        self.kind = kind
        let cleanSource = sourceOrgan.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceOrgan = cleanSource.isEmpty ? "unknown" : String(cleanSource.prefix(80))
        self.occurredAt = occurredAt
        self.intensity = intensity.clamped01()
        self.valence = valence.map { $0.clampedSigned() }
        self.arousal = arousal.map { $0.clamped01() }
        self.metadata = Self.boundedMetadata(metadata, bounds: bounds, kind: kind)
    }

    public static func boundedMetadata(
        _ metadata: [String: JSONValue],
        bounds: OrganismMetadataBounds = .defaults,
        kind: SomaticSignalKind? = nil
    ) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for key in metadata.keys.sorted().prefix(bounds.maximumKeys) {
            let cleanKey = String(key.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            guard !cleanKey.isEmpty else { continue }
            var keyBounds = bounds
            if kind == .horizonRefresh {
                if key == OrganismHorizonRegister.metadataKey, case .array(let sources)? = metadata[key] {
                    keyBounds.maximumArrayItems = sources.count
                } else if key == OrganismHorizonRegister.peerJobsKey || key == OrganismHorizonRegister.acknowledgedKey {
                    keyBounds.maximumArrayItems = OrganismHorizonRegister.maximumPeerJobs
                }
            }
            out[cleanKey] = JSONValueBounding.bounded(
                metadata[key] ?? .null,
                bounds: keyBounds,
                keyPath: cleanKey.lowercased(),
                depth: 0
            )
        }
        return out
    }
}
