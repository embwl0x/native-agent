import Foundation
// Blueprint: | `MicrophoneFace.swift` | Whether a recording holds the Mac microphone, so the window's own sounds stop and stay stopped |

public struct MicrophoneFace: FaceValue {
    public let isHeld: Bool
    public init(isHeld: Bool) { self.isHeld = isHeld }
}
