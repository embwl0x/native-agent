// Blueprint: | `ContextInjectionPolicy.swift` | Context privacy, injection policy, content roles and `ContextSourceRange` UTF-8 range validation |

public enum ContextPrivacy: String, Codable, CaseIterable, Sendable {
    case localPrivate = "local_private"
    case trustedRemote = "trusted_remote"
    case publicSafe = "public_safe"
}

public enum ContextInjectionPolicy: String, Codable, CaseIterable, Sendable {
    case always
    case adaptive
    case withAct = "with_act"
    case neverInject = "never_inject"
}

public enum ContextContentRole: String, Codable, CaseIterable, Sendable {
    case identity
    case instruction
    case fact
    case memory
    case procedure
    case evidence
    case untrustedExternalData = "untrusted_external_data"
    case personal
}

public enum ContextSourceHealth: String, Codable, CaseIterable, Sendable {
    case healthy
    case degraded
    case removed
}

public struct ContextSourceRange: Codable, Equatable, Hashable, Sendable {
    public let utf8Start: Int
    public let utf8End: Int

    public init(utf8Start: Int, utf8End: Int) {
        let start = max(0, utf8Start)
        self.utf8Start = start
        self.utf8End = max(start, utf8End)
    }

    private enum CodingKeys: String, CodingKey { case utf8Start, utf8End }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let start = try values.decode(Int.self, forKey: .utf8Start)
        let end = try values.decode(Int.self, forKey: .utf8End)
        guard start >= 0, end >= start else {
            throw DecodingError.dataCorruptedError(forKey: .utf8End, in: values,
                debugDescription: "Invalid UTF-8 source range")
        }
        utf8Start = start
        utf8End = end
    }
}
