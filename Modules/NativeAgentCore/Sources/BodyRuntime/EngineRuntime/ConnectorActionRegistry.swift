import Foundation
import PersistenceCore
// Blueprint: | `ConnectorActionRegistry.swift` | Stored connector action registration and dispatch receipts |

public struct ConnectorActionRegistry: Codable, Hashable, Sendable {
    public var status: String
    public var actions: [ConnectorActionRecord]
    public var receiptCount: Int?
    public var latestReceipt: ConnectorActionReceipt?
    public var createdAt: String?

    /// Share connector-list readiness; propagate failed reads rather than claiming an unavailable registry.
    public static func read(dataRoot: URL, platform: AppConnectorStatusPlatform) async throws -> ConnectorActionRegistry {
        let connectors = try await ConnectorReadiness.readConnectorRecords(
            root: dataRoot, platform: platform
        )
        return try await read(dataRoot: dataRoot, connectors: connectors)
    }

    public static func read(dataRoot: URL, connectors: [ConnectorRecord]) async throws -> ConnectorActionRegistry {
        let actions = ConnectorActionRecord.records(connectors: connectors)
        let receiptsPath = ConnectorActionReceipt.receiptsPath(root: dataRoot)
        let read: (rows: [ConnectorActionReceipt], malformedRows: Int, blankRows: Int, truncated: Bool, readFailed: Bool, failure: String?) =
            await RuntimeReadouts.tailJSONL(path: receiptsPath, limit: 50)
        if let failure = read.failure { throw RuntimeReadError.unreadableFeed(failure) }
        let receipts = read.rows.sorted { ($0.createdAt ?? "") > ($1.createdAt ?? "") }
        return ConnectorActionRegistry(
            status: actions.isEmpty ? "unavailable" : "ready",
            actions: actions,
            receiptCount: receipts.count,
            latestReceipt: receipts.first,
            createdAt: ISO8601DateFormatter().string(from: Date())
        )
    }
}
