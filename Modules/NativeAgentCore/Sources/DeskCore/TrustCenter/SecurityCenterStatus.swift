// Blueprint: | `SecurityCenterStatus.swift` | Security policy status and flags |

public struct SecurityStatusFlag: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var status: String
    public var detail: String
    public var enabled: Bool
}

public struct SecurityCenterStatus: Codable, Sendable, Equatable {
    public var status: String
    public var mode: String
    public var developerMode: Bool
    public var fullMac: Bool
    public var killSwitchEnabled: Bool
    public var trustedOrigins: Int
    public var auditReceiptsPath: String
    public var flags: [SecurityStatusFlag]
    public var recentReceipts: [SecurityReceiptSummary]
}
