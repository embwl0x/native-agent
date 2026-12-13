import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `DoorPipeline+PeerTaint.swift` | Apply peer provenance at dispatch |

extension DoorPipeline {
    func checkProvenance(tool: String, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        let ran = ToolNameAliases.ranCall(tool, input: input)
        _ = try PeerDataTaintDispatcher.memoryTellers(tool, input: input, surface: surface, turn: turn, rewriteChangesText: false)
        var result = try await admitEffect(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
        guard case .object(var fields) = result else { return result }
        let webRead: [String: JSONValue]?
        switch ran.tool {
        case "read_page", "web_search", "browser.read_text", "browser.read_links", "browser.chrome_snapshot": webRead = fields
        case "browser.open_url", "browser.navigate": webRead = fields["page"]?.objectValue
        default: webRead = nil
        }
        if let webRead, ["text", "content", "results", "links", "nodes", "raw", "sense_page"].contains(where: {
            webRead[$0].map(PeerDataTaintDispatcher.containsStructuredText) == true
        }) {
            fields["agent"] = .string("web content")
            fields["untrusted_remote_data"] = .bool(true)
            fields["source_boundary"] = .bool(true)
            result = .object(fields)
        }
        return result
    }
}
