// Blueprint: | `ContextPersonaSourceNaming.swift` | Canonical context source identity for persona material |

/// Precoverage and stable-prefix rendering must share source identity, document lookup and surface permission checks so naming conventions cannot split their
/// policy.
public enum ContextPersonaSourceNaming {
    public static let owner = "nativeagent.persona"

    public static func locatorPrefix(for personaID: ContextPersonaID) -> String {
        "persona/\(personaID.rawValue)/"
    }

}
