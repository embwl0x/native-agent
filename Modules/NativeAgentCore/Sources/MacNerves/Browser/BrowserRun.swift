import Foundation
import PersistenceCore
// Blueprint: | `BrowserRun.swift` | Durable browser run result and rendering fields |

public struct BrowserRun: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var url: String?
    public var domain: String?
    public var status: String
    public var dryRun: Bool?
    public var visible: Bool?
    public var opened: Bool?
    public var approvalId: String?
    public var createdAt: String?
    public var sourceReceipt: JSONValue?
    public var screenshotReceipt: JSONValue?
    public init(
        id: String,
        url: String? = nil,
        domain: String? = nil,
        status: String,
        dryRun: Bool? = nil,
        visible: Bool? = nil,
        opened: Bool? = nil,
        approvalId: String? = nil,
        createdAt: String? = nil,
        sourceReceipt: JSONValue? = nil,
        screenshotReceipt: JSONValue? = nil
    ) {
        self.id = id
        self.url = url
        self.domain = domain
        self.status = status
        self.dryRun = dryRun
        self.visible = visible
        self.opened = opened
        self.approvalId = approvalId
        self.createdAt = createdAt
        self.sourceReceipt = sourceReceipt
        self.screenshotReceipt = screenshotReceipt
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension BrowserRun {
    init(row: JSONValue) throws {
        let row = try JSONRow(row)
        self.init(
            id: try row.string("id"), url: try row.optionalString("url"), domain: try row.optionalString("domain"),
            status: try row.string("status"), dryRun: try row.optionalBool("dryRun"),
            visible: try row.optionalBool("visible"), opened: try row.optionalBool("opened"),
            approvalId: try row.optionalString("approvalId"), createdAt: try row.optionalString("createdAt"),
            sourceReceipt: row.optionalValue("sourceReceipt"), screenshotReceipt: row.optionalValue("screenshotReceipt"))
    }
}
