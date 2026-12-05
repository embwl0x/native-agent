import Foundation
import NativeAgentCore
import SenseCore
// Blueprint: | `Turn+ChatTools.swift` | `Turn` holds approved model override, image-generation admission and Make evidence |

private enum ModelOverridePart: NativeAgentCore.TurnPart { static let unset: InlineInteractionModelOverride.Binding? = nil }
private enum ImageGenerationFullMacPart: NativeAgentCore.TurnPart { static let unset: Bool = false }
private enum MakeRegistrationPart: NativeAgentCore.TurnPart { static let unset: MakeRegistration? = nil }

extension Turn {
    /// Only the native generation receipt supplies paths for this registration's nested make.add call.
    public var makeRegistration: MakeRegistration? {
        get { self[MakeRegistrationPart.self] }
        set { self[MakeRegistrationPart.self] = newValue }
    }
    public var modelOverride: InlineInteractionModelOverride.Binding? {
        get { self[ModelOverridePart.self] }
        set { self[ModelOverridePart.self] = newValue }
    }
    var imageGenerationFullMac: Bool {
        get { self[ImageGenerationFullMacPart.self] }
        set { self[ImageGenerationFullMacPart.self] = newValue }
    }
}
