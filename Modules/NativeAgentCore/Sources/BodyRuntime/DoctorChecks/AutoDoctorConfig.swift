// Blueprint: | `AutoDoctorConfig.swift` | Retain checked automatic Doctor configuration |

public struct AutoDoctorConfig: Codable, Hashable, Sendable {
    public var enabled: Bool?
    public var runOnStartup: Bool?
    public var intervalSeconds: Int?
    public var readError: String?
    public init() {}
}
