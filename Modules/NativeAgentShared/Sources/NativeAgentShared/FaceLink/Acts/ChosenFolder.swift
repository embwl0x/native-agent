// Blueprint: | `ChosenFolder.swift` | Folder selection and granted resource |

public struct ChosenFolder: Codable, Sendable, Equatable {
    public var label: String
    public var resource: ResourceGrant

    public init(label: String, resource: ResourceGrant) {
        self.label = label
        self.resource = resource
    }

    private enum CodingKeys: String, CodingKey { case label, grant, resource, writable }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard !values.contains(.resource), !values.contains(.writable) else {
            throw DecodingError.dataCorruptedError(forKey: .grant, in: values, debugDescription: "Unexpected folder selection fields.")
        }
        label = try values.decode(String.self, forKey: .label)
        resource = try values.decode(ResourceGrant.self, forKey: .grant)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(label, forKey: .label)
        try values.encode(resource, forKey: .grant)
    }
}
