// Blueprint: | `QuietProviderModel.swift` | Provider model facts used in Settings |

public struct QuietProviderModel: Sendable {
    public let id: String
    public let defaultEffort: String
    public let efforts: [String]
    public let supportsFast: Bool
    public let reasoningCapabilitiesKnown: Bool
    public let offered: Bool
    public let refusal: String?

    public init(id: String, defaultEffort: String, efforts: [String], supportsFast: Bool, reasoningCapabilitiesKnown: Bool = true,
                offered: Bool = true, refusal: String? = nil) {
        self.id = id
        self.defaultEffort = defaultEffort
        self.efforts = efforts
        self.supportsFast = supportsFast
        self.reasoningCapabilitiesKnown = reasoningCapabilitiesKnown
        self.offered = offered
        self.refusal = refusal
    }
}
