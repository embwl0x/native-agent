// Blueprint: | `AttentionSurface.swift` | Define eligible attention delivery surfaces |

public enum AttentionSurface: String, Sendable, CaseIterable, Codable {
    case chat
    case ios
    case telegram
    case slack
}
