import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ConnectorRegistryActions.swift` | Workspace registry reads and writes; disconnect intent precedes credential removal |

public struct ConnectorRegistryProjectionPort: Sendable {
    public let defaultName: @Sendable (String) -> String
    public let overlay: @Sendable ([String: JSONValue], URL) -> [String: JSONValue]
    public init(
        defaultName: @escaping @Sendable (String) -> String,
        overlay: @escaping @Sendable ([String: JSONValue], URL) -> [String: JSONValue]
    ) {
        self.defaultName = defaultName
        self.overlay = overlay
    }
}

public enum ConnectorRegistryActions {
    public static func disconnectSlack(root: URL) async throws {
        try SlackCredentials.recoverPendingSave(dataRoot: root)
        _ = try await ConnectorOAuthRegistry.mutateConnectorRegistryEntry(
            root: root, provider: "slack", createIfMissing: false,
            publish: { _, write in
                try await SlackCredentials.revoke(dataRoot: root, publishRegistry: write)
            }) { entry in
            entry[ConnectorOAuthRegistry.decisionField] = ConnectorOAuthRegistry.ConnectionDecision.disconnected.value
            entry["enabled"] = nil
            entry["authState"] = .string("not_connected")
            entry[SlackCredentials.generationField] = .string(UUID().uuidString)
            entry["healthStatus"] = .string("planned")
            entry["updatedAt"] = .string(ManifestSigner.isoTimestamp(Date()))
        }
    }

    public static func updateConnector(
        id: String,
        enabled: Bool,
        root: URL,
        projection: ConnectorRegistryProjectionPort
    ) async throws -> JSONValue {
        let normalizedID = ConnectorOAuthRegistry.normalizedConnectorID(id)
        guard let currentEntry = try await ConnectorOAuthRegistry.readConnectorRegistryEntry(
            root: root,
            provider: normalizedID
        ) else {
            throw NSError(domain: "NativeAgentConnectorMutation", code: -404, userInfo: [
                NSLocalizedDescriptionKey: "Connector \(normalizedID) is not registered."
            ])
        }
        let registryToggleOwners: Set<String> = ["local_files", "slack"]
        guard registryToggleOwners.contains(normalizedID) else {
            throw NSError(domain: "NativeAgentConnectorMutation", code: -409, userInfo: [
                NSLocalizedDescriptionKey:
                    "\(projection.defaultName(normalizedID)) is controlled by its canonical setup surface."
            ])
        }
        if enabled {
            let runtime = projection.overlay(currentEntry, root)
            let health = runtime["healthStatus"]?.stringValue?.lowercased()
            let hasVerifiedReadiness = normalizedID == "local_files" || health == "ok"
            guard hasVerifiedReadiness else {
                throw NSError(domain: "NativeAgentConnectorMutation", code: -409, userInfo: [
                    NSLocalizedDescriptionKey:
                        "Configure and verify \(projection.defaultName(normalizedID)) before enabling it."
                ])
            }
        }
        let resultEntry: [String: JSONValue]
        if normalizedID == "slack" {
            resultEntry = try await SlackCredentials.setSocketModeEnabled(enabled, dataRoot: root)
        } else {
            resultEntry = try await ConnectorOAuthRegistry.mutateConnectorRegistryEntry(
                root: root, provider: normalizedID, createIfMissing: false
            ) { entry in
                entry["enabled"] = .bool(enabled)
                entry["updatedAt"] = .string(ManifestSigner.isoTimestamp(Date()))
            }
        }
        let overlay = projection.overlay(resultEntry, root)
        return .object(overlay)
    }

    public static func addWorkspace(
        name: String,
        path: String,
        permissions: [String],
        root: URL
    ) async throws -> (added: WorkspaceRecord, refreshed: [WorkspaceRecord], verified: Bool) {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedName.isEmpty else {
            throw workspaceValidationError("Enter a workspace name.")
        }
        let requestedURL = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard unsafe FileManager.default.fileExists(atPath: requestedURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw workspaceValidationError("Workspace path must be an existing folder.")
        }
        let resolvedURL = requestedURL.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedURL.path == requestedURL.path else {
            throw workspaceValidationError("Workspace paths cannot use symlinks.")
        }

        let record = WorkspaceRecord(
            id: UUID().uuidString,
            name: cleanedName,
            path: requestedURL.path,
            permissions: permissions,
            createdAt: NativeTimestampFormat.plainZulu(Date())
        )
        let refreshed = try workspaces(at: workspaceRegistryPath(root: root)).edit { rows in
            for existing in rows where !existing.path.isEmpty {
                let candidate = requestedURL.path
                let prior = URL(fileURLWithPath: existing.path).standardizedFileURL.path
                let tail = NativeAgentWorkspaceRoot.relativePath(candidate, under: prior)
                if tail == "" {
                    throw workspaceValidationError("That workspace is already registered.")
                }
                if tail != nil || NativeAgentWorkspaceRoot.relativePath(prior, under: candidate) != nil {
                    throw workspaceValidationError("Workspace folders cannot overlap.")
                }
            }
            rows.append(record)
            return rows
        }
        return (record, refreshed, refreshed.contains { $0.id == record.id })
    }

    private static func workspaceValidationError(_ message: String) -> NSError {
        NSError(domain: "NativeAgentWorkspace", code: 422, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func workspaceRegistryPath(root: URL) -> URL {
        root.appendingPathComponent("connectors/workspaces.json")
    }

    static func workspaces(at path: URL) -> Kept<[WorkspaceRecord]> {
        .at(path, empty: [], form: .json([.sortedKeys, .prettyPrinted]).namingDamage { _ in
            PersistenceCoreError.ioFailure("\(path.path) is not a list of workspaces; repair it before using workspaces")
        })
    }

    public static func listWorkspaces(root: URL) throws -> [WorkspaceRecord] {
        try workspaces(at: workspaceRegistryPath(root: root)).read()
    }
}

public struct WorkspaceRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var path: String
    public var permissions: [String]
    public var createdAt: String
    public init(id: String, name: String, path: String, permissions: [String], createdAt: String) {
        self.id = id; self.name = name; self.path = path; self.permissions = permissions
        self.createdAt = createdAt
    }
}
