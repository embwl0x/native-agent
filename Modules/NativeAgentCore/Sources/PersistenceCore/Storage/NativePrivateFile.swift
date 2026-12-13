import Foundation

// Blueprint: | `NativePrivateFile.swift` | `NativePrivateFile.write`: atomic private-file replacement with 0600 at creation, without a chmod exposure window |

public enum NativePrivateFile {
    @discardableResult
    public static func write(_ data: Data, to destination: URL) -> Bool {
        do {
            _ = try DurableFiles.writeDataAtomicDurable(data, to: destination, trackingRevision: false, privateFile: true)
            return true
        } catch { return false }
    }
}
