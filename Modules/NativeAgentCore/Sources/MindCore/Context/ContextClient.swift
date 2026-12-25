import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ContextClient.swift` | `ContextClient`: current feature-surface lookup with one typed query and bounded results |


public struct ContextLookupResult: DoorAnswer {
    public struct Feature: DoorAnswer {
        public let id: String
        public let name: String
        public let description: String
        public let status: String
        public let triggers: [String]
        public let permissions: [String]
        public let riskClass: String
        public let endpoints: [String]

        init(_ record: FeatureSurfaceRecord) {
            (id, name, description, status) = (record.id, record.name, record.description, record.status)
            (triggers, permissions) = (record.triggers, record.permissions)
            (riskClass, endpoints) = (record.riskClass, record.endpoints)
        }
    }

    public let query: String
    public let features: [Feature]
}


public actor ContextClient {
    private let now: @Sendable () -> Date
    public init(
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.now = now
    }

    public func lookup(query: String) -> ContextLookupResult {
        let createdAt = NativeTimestampFormat.flooredOptionalMicrosecondUTCOffset(now())
        let records = featureSurfaceRecords(nowISO: createdAt)
        let needle = query.lowercased()
        let filtered = needle.isEmpty ? records : records.filter {
            $0.name.lowercased().contains(needle) || $0.description.lowercased().contains(needle)
        }
        return ContextLookupResult(query: query, features: filtered.prefix(30).map(ContextLookupResult.Feature.init))
    }
}
