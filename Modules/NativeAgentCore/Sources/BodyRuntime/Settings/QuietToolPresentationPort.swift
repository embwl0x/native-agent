import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `QuietToolPresentationPort.swift` | Page presentation interface |

@MainActor public protocol QuietToolPresentationPort: Sendable {
    var pages: [QuietToolPage] { get async throws }
    var currentPage: QuietToolPage? { get }
    var visiblePageInput: [String: JSONValue]? { get }
    func page(named: String) async -> (page: QuietToolPage?, pages: [QuietToolPage], failure: ToolFailureError?)
    func contextReceiptRead(input: [String: JSONValue]) async -> JSONValue
    func agentViewRead(input: [String: JSONValue]) async -> JSONValue
    func pageScreenshot(input: [String: JSONValue], imageSink: LocalToolImage.Sink?) async -> JSONValue
}
