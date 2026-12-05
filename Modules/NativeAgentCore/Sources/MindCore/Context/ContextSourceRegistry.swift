import Foundation
import PersistenceCore
// Blueprint: | `ContextSourceRegistry.swift` | Source registrations, inventories and health publication |

public struct ContextSourceRegistration: Sendable, Equatable {
    public let descriptor: ContextSourceDescriptor
    public let fileURL: URL
    public let allowedRoot: URL

    public init(
        descriptor: ContextSourceDescriptor,
        fileURL: URL,
        allowedRoot: URL
    ) {
        self.descriptor = descriptor
        self.fileURL = fileURL
        self.allowedRoot = allowedRoot
    }
}

public enum ContextSourceRegistryError: Error, Equatable, Sendable {
    case nonFileURL(String)
    case rootNotAllowed(String)
    case sourceOutsideRoot(source: String, root: String)
    case duplicateSource(String)
}

/// Explicit source allowlist. Registering one project file never authorizes a scan of its parent tree or any other path on the Mac.
public actor ContextSourceRegistry {
    private let healthEvents: ContextHealthEvents
    private var allowedRoots: Set<URL>
    private var registrations: [ContextSourceID: ContextSourceRegistration] = [:]
    private var authoritativeOwners: Set<String> = []

    public init(allowedRoots: [URL] = [], healthEvents: ContextHealthEvents = ContextHealthEvents()) throws {
        self.healthEvents = healthEvents
        self.allowedRoots = try Set(allowedRoots.map(Self.canonicalFileURL))
    }

    public func addAllowedRoot(_ root: URL) throws {
        allowedRoots.insert(try Self.canonicalFileURL(root))
    }

    public func replaceOwned(
        owner: String,
        with replacements: [ContextSourceRegistration]
    ) throws {
        var normalized: [ContextSourceID: ContextSourceRegistration] = [:]
        for replacement in replacements {
            guard replacement.descriptor.owner == owner else { continue }
            let value = try normalizedRegistration(replacement)
            guard normalized.updateValue(value, forKey: value.descriptor.id) == nil else {
                throw ContextSourceRegistryError.duplicateSource(value.descriptor.id.rawValue)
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

    /// `replaceOwned` declares each owner's complete inventory, including an empty inventory so a removed owner's last source can be retired even when
    /// discovery starts against a persisted generation.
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

    public func registrations(affectedBy directory: URL) throws -> [ContextSourceRegistration] {
        let canonicalDirectory = try Self.canonicalFileURL(directory)
        return registrations.values
            .filter { registration in
                let parent = registration.fileURL.deletingLastPathComponent()
                return NativeAgentWorkspaceRoot.relativePath(parent.path, under: canonicalDirectory.path) != nil
                    || NativeAgentWorkspaceRoot.relativePath(canonicalDirectory.path, under: parent.path) != nil
            }
            .sorted { $0.descriptor.id < $1.descriptor.id }
    }

    public func watchedDirectories() -> [URL] {
        var directories = Set(registrations.values.map { $0.fileURL.deletingLastPathComponent() })
        // Parent watches catch directory replacement so the child watch can be rearmed after editors or migrations swap whole directories.
        for directory in Array(directories) {
            directories.insert(directory.deletingLastPathComponent())
        }
        return directories.sorted { $0.path < $1.path }
    }

    private static func canonicalFileURL(_ url: URL) throws -> URL {
        guard url.isFileURL else {
            throw ContextSourceRegistryError.nonFileURL(url.absoluteString)
        }
        return NativeAgentWorkspaceRoot.canonicalFileURL(url,
            followFinalLink: FileManager.default.fileExists(atPath: url.standardizedFileURL.path))
    }

    private func normalizedRegistration(
        _ registration: ContextSourceRegistration
    ) throws -> ContextSourceRegistration {
        let source = try Self.canonicalFileURL(registration.fileURL)
        let declaredRoot = try Self.canonicalFileURL(registration.allowedRoot)
        guard allowedRoots.contains(declaredRoot) else {
            throw ContextSourceRegistryError.rootNotAllowed(declaredRoot.path)
        }
        guard NativeAgentWorkspaceRoot.relativePath(source.path, under: declaredRoot.path) != nil else {
            throw ContextSourceRegistryError.sourceOutsideRoot(
                source: source.path,
                root: declaredRoot.path
            )
        }
        return ContextSourceRegistration(
            descriptor: registration.descriptor,
            fileURL: source,
            allowedRoot: declaredRoot
        )
    }
}
