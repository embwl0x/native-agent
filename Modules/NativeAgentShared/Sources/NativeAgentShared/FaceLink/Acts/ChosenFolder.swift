// Blueprint: | `ChosenFolder.swift` | Folder selection and granted resource |

public struct ChosenFolder: Codable, Sendable, Equatable {
    public var label: String
    public var resource: ResourceGrant
    public private(set) var hasConsistentConsent = true

    public init(label: String, resource: ResourceGrant) {
        self.label = label
        self.resource = resource
    }

    private enum CodingKeys: String, CodingKey { case label, grant, resource, writable }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let label = try values.decode(String.self, forKey: .label)
        if values.contains(.grant) {
            guard !values.contains(.resource), !values.contains(.writable) else {
                throw DecodingError.dataCorruptedError(forKey: .grant, in: values, debugDescription: "Mixed folder selection formats.")
            }
            self.init(label: label, resource: try values.decode(ResourceGrant.self, forKey: .grant))
        } else {
            let resource = try values.decode(ResourceGrant.self, forKey: .resource)
            let writable = try values.decode(Bool.self, forKey: .writable)
            self.init(label: label, resource: resource)
            hasConsistentConsent = writable == resource.writable
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(label, forKey: .label)
        if hasConsistentConsent {
            try values.encode(resource, forKey: .grant)
        } else {
            try values.encode(resource, forKey: .resource)
            try values.encode(!resource.writable, forKey: .writable)
        }
    }
}
