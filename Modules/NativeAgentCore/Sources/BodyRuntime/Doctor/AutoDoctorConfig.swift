// Blueprint: | `AutoDoctorConfig.swift` | Retain checked automatic Doctor configuration |

public struct AutoDoctorConfig: Codable, Hashable, Sendable {
    static let minimumIntervalSeconds = 3600
    static let defaultIntervalSeconds = 7 * 24 * 60 * 60

    public var enabled: Bool?
    public var runOnStartup: Bool?
    public var intervalSeconds: Int?
    public var readError: String?
    public init() {}
}
