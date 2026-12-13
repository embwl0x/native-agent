import Foundation
// Blueprint: | `Modules/NativeAgentCore/Sources/SenseCore/Senses/SenseHostLocator.swift` | Installed helper address |

public enum SenseHostLocator {
    public static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/NativeAgentSenseHost")
    }
}
