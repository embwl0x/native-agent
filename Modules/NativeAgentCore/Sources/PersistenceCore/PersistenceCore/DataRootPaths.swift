import Foundation
// Blueprint: | `DataRootPaths.swift` | Build canonical chat and memory paths beneath a data root |

package enum DataRootPaths {
    package static func chatDirectory(in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("chat", isDirectory: true)
    }

    package static func chatSessionIndex(in dataRoot: URL) -> URL {
        chatDirectory(in: dataRoot).appendingPathComponent("sessions.json")
    }

    package static func memoryDatabase(in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("memory", isDirectory: true).appendingPathComponent("memory.sqlite")
    }
}
