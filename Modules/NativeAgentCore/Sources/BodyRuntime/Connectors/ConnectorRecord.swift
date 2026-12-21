import Foundation
import DeskCore
import PersistenceCore
// Blueprint: | `ConnectorRecord.swift` | `ConnectorRecord`, `ConnectorActionRecord` and descriptor readiness projection |

public struct ConnectorRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String = ""
    public var kind: String = ""
    public var description: String = ""
    public var enabled: Bool = false
    public var authState: String?
    public var healthStatus: String?
    public var riskClass: String?
    public var permissions: [String]?
    public var actions: [String]?
    public var lastCheckedAt: String?
    public var updatedAt: String?
    public var runtimeStatus: String?
    public var runtimeDetail: String?
    public var runtimeUpdatedAt: String?

    public var canToggle: Bool {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return id != "browser" && id != "telegram"
            && (id == "local_files" || ConnectorWizardSetupRoute.resolve(provider: id) != .unavailable)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.authState = try c.decodeIfPresent(String.self, forKey: .authState)
        self.healthStatus = try c.decodeIfPresent(String.self, forKey: .healthStatus)
        self.riskClass = try c.decodeIfPresent(String.self, forKey: .riskClass)
        self.permissions = try c.decodeIfPresent([String].self, forKey: .permissions)
        self.actions = try c.decodeIfPresent([String].self, forKey: .actions)
        self.lastCheckedAt = try c.decodeIfPresent(String.self, forKey: .lastCheckedAt)
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
        self.runtimeStatus = try c.decodeIfPresent(String.self, forKey: .runtimeStatus)
        self.runtimeDetail = try c.decodeIfPresent(String.self, forKey: .runtimeDetail)
        self.runtimeUpdatedAt = try c.decodeIfPresent(String.self, forKey: .runtimeUpdatedAt)
    }
}

public struct ConnectorActionRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var connectorId: String?
    public var name: String
    public var userTitle: String?
    public var userLine: String?
    public var risk: String?
    public var dryRunAvailable: Bool?
    public var requiresApproval: Bool?
    public var connectorStatus: String?
    public var authState: String?
    public var enabled: Bool?
}

extension ConnectorActionRecord {
    public static func records(connectors: [ConnectorRecord]) -> [ConnectorActionRecord] {
        var byID: [String: ConnectorRecord] = [:]
        for connector in connectors {
            byID[ConnectorOAuthRegistry.normalizedConnectorID(connector.id)] = connector
        }
        return connectorActionDescriptors().map { descriptor in
            let key = ConnectorOAuthRegistry.normalizedConnectorID(descriptor.connectorId)
            let connector = byID[key]
            return ConnectorActionRecord(
                id: descriptor.id,
                connectorId: descriptor.connectorId,
                name: descriptor.name ?? descriptor.id,
                userTitle: descriptor.userTitle,
                userLine: descriptor.userLine,
                risk: descriptor.risk,
                dryRunAvailable: descriptor.dryRunAvailable,
                requiresApproval: descriptor.requiresApproval,
                connectorStatus: connector?.healthStatus,
                authState: connector?.authState,
                enabled: connector?.enabled
            )
        }
    }
}
