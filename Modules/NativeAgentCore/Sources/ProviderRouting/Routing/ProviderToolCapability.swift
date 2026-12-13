import NativeAgentCore
import Foundation

// Blueprint: | `ProviderToolCapability.swift` | `ProviderToolCapability`: adapter-declared wire grammar |

public enum ProviderToolWire: Sendable, Equatable {
    case native
    case textMarkers
    case unsupported
}

public protocol ProviderTransportCapabilities: Sendable {
    static var toolWire: ProviderToolWire { get }
    static var carriesImages: Bool { get }
}

extension ProviderTransportCapabilities {
    public static var carriesImages: Bool { true }
}

extension CodexProcess: ProviderTransportCapabilities {}

public enum ProviderToolCapability {
    static func transport(providerID: String) -> (any ProviderTransportCapabilities.Type)? {
        ProviderRegistry.profiles.first { $0.id == providerID }?.capabilities
    }

    public static func wire(providerID: String) -> ProviderToolWire {
        transport(providerID: providerID)?.toolWire ?? .unsupported
    }

    public static func carriesImages(providerID: String) -> Bool {
        transport(providerID: providerID)?.carriesImages ?? false
    }
}
