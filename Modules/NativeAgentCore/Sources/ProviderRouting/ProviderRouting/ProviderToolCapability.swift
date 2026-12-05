import NativeAgentCore
import Foundation

// Blueprint: | `ProviderToolCapability.swift` | `ProviderToolCapability`: adapter-declared wire grammar |

public enum ProviderToolWire: Sendable, Equatable {
    case native
    /// The catalog as prose, calls as markers in the reply. The Claude subscription rejects a request body that carries `tools`.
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

    public static func supportsTools(providerID: String) -> Bool {
        wire(providerID: providerID) != .unsupported
    }

    public static func carriesImages(providerID: String) -> Bool {
        transport(providerID: providerID)?.carriesImages ?? false
    }

    public static let unavailableNote = """
        This account cannot use tools in NativeAgent; choose ChatGPT (OAuth) or another account for tasks that read \
        pages or files.
        """

    static func recordOfferedTools(providerID: String, tools: [LLMToolSchema]?, call: LLMCall) {
        if tools?.isEmpty == false, !supportsTools(providerID: providerID) {
            call.turn?.capabilityNote?(unavailableNote)
        }
    }
}
