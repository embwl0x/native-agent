import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `BrowserToolPlatformPort.swift` | Platform browser operations |

public struct BrowserToolPlatformPort: Sendable {
    public let setUpChrome: @Sendable () async throws -> (folder: URL?, message: String)
    public let readStatus: @Sendable () async throws -> JSONValue
    public let runNativeAction: @Sendable (String, Bool, [String: JSONValue], Turn, AppActionExecution) async throws -> JSONValue
    public init(
        setUpChrome: @escaping @Sendable () async throws -> (folder: URL?, message: String),
        readStatus: @escaping @Sendable () async throws -> JSONValue,
        runNativeAction: @escaping @Sendable (String, Bool, [String: JSONValue], Turn, AppActionExecution) async throws -> JSONValue
    ) { self.setUpChrome = setUpChrome; self.readStatus = readStatus; self.runNativeAction = runNativeAction }
}
