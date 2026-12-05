// Blueprint: | `HazeColor.swift` | Saved haze palette and shade projection |

public enum HazeColor: String, CaseIterable, Identifiable, Sendable {
    case teal, blue, violet, rose, amber, forest, graphite
    /// An unsupported saved value has no selected hue until the user repairs it.
    case unavailable

    public static let allCases: [Self] = [.teal, .blue, .violet, .rose, .amber, .forest, .graphite]

    public static let key = "nativeagent.hazeColor"
    public static let storageKey = key
    public static let defaultValue: HazeColor = .teal

    public init(stored raw: String) { self = HazeColor(rawValue: raw) ?? .unavailable }

    public var id: String { rawValue }

    public var shades: [UInt] {
        switch self {
        case .unavailable: return [0x000000, 0x000000, 0x000000]
        case .teal:     return [0x17A597, 0x0F7C78, 0x1CB8A6]
        case .blue:     return [0x2F6FD6, 0x1F4FA8, 0x3C86E8]
        case .violet:   return [0x7A52D6, 0x5A3AA8, 0x8D66EA]
        case .rose:     return [0xC9486E, 0x9C3456, 0xDC5F84]
        case .amber:    return [0xC9852C, 0x9C6220, 0xDC9A3D]
        case .forest:   return [0x3F9A52, 0x2C753C, 0x4FB064]
        case .graphite: return [0x6B7280, 0x4B5260, 0x7D8595]
        }
    }

}
