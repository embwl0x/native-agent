import Foundation
// Blueprint: | `ContextSourceRegistry.swift` | Source registrations, inventories and health publication |

public struct ContextSourceRegistration: Sendable, Equatable {
    public let descriptor: ContextSourceDescriptor

    public init(descriptor: ContextSourceDescriptor) {
        self.descriptor = descriptor
    }
}

public enum ContextSourceRegistryError: Error, Equatable, Sendable {
    case duplicateSource(String)
}

public actor ContextSourceRegistry {
    private let healthEvents: ContextHealthEvents
    private var registrations: [ContextSourceID: ContextSourceRegistration] = [:]
    private var authoritativeOwners: Set<String> = []

    public init(healthEvents: ContextHealthEvents = ContextHealthEvents()) {
        self.healthEvents = healthEvents
    }

    public func replaceOwned(
        owner: String,
        with replacements: [ContextSourceRegistration]
    ) throws {
        var normalized: [ContextSourceID: ContextSourceRegistration] = [:]
        for replacement in replacements {
            guard replacement.descriptor.owner == owner else { continue }
            guard normalized.updateValue(replacement, forKey: replacement.descriptor.id) == nil else {
                throw ContextSourceRegistryError.duplicateSource(replacement.descriptor.id.rawValue)
            }
        }
        let ownedIDs = registrations.compactMap { id, registration in
            registration.descriptor.owner == owner ? id : nil
        }
        let previousCount = registrations.count
        for id in ownedIDs {
            registrations[id] = nil
        }
        for (id, registration) in normalized {
            registrations[id] = registration
        }
        authoritativeOwners.insert(owner)
        if registrations.count != previousCount { healthEvents.signal() }
    }

    public func authoritativeSourceIDsByOwner() -> [String: Set<ContextSourceID>] {
        var result = Dictionary(uniqueKeysWithValues: authoritativeOwners.map {
            ($0, Set<ContextSourceID>())
        })
        for registration in registrations.values where
            authoritativeOwners.contains(registration.descriptor.owner) {
            result[registration.descriptor.owner, default: []].insert(registration.descriptor.id)
        }
        return result
    }

    public func allRegistrations() -> [ContextSourceRegistration] {
        registrations.values.sorted { $0.descriptor.id < $1.descriptor.id }
    }
}
