#if os(iOS)
import Synchronization
import UIKit
#endif
// Blueprint: | `PhoneDevice.swift` | The device's word for itself, read from UIKit at launch for use even off the main actor |

public enum PhoneDevice {
    #if os(iOS)
    private static let model = Mutex("device")

    @MainActor public static func identify() {
        let name = UIDevice.current.model
        model.withLock { $0 = name }
    }

    public static var name: String { model.withLock { $0 } }
    public static let symbol = name.lowercased()
    public static let savedLine = "Saved on this \(name)"
    #else
    public static let name = "iPhone or iPad"
    #endif
}
