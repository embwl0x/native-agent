import MacNerves
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ProviderToolResultPage.swift` | Redact, retain and project provider results |

package enum ProviderToolResultPage {
    package static let defaultMaxUTF8Bytes = 48_000

    package struct RedactedBody: Sendable {
        package let content: String
        package let parsed: JSONValue?

        fileprivate init(content: String, parsed: JSONValue?) {
            self.content = content
            self.parsed = parsed
        }
    }

    struct Source: Sendable {
        fileprivate let content: String
        let parsed: JSONValue?

        init(_ content: String) {
            self.content = content
            parsed = try? JSONValue.parse(Data(content.utf8))
        }
    }

    private static func redact(_ source: Source) throws -> (redacted: String, serialized: String, redactedValue: JSONValue?) {
        let redactedValue = source.parsed.map { TurnTraceRedactor.redactValue($0) }
        let serialized = try redactedValue?.serialize(pretty: false) ?? source.content
        return (ChatSecretRedactor.redactText(serialized), serialized, redactedValue)
    }

    package static func redactedText(_ content: String) throws -> String {
        try redact(Source(content)).redacted
    }

    package struct View: Sendable {
        package let content: String
        package let recovery: JSONValue?
        package let failed: Bool
    }

    @concurrent package static func project(
        toolName: String,
        content: String,
        dataRoot: URL?,
        turn: Turn,
        originalResultClass: ChatToolOutcome.ExactResultClass,
        appDoor: Bool,
        inlineLimit: Int = defaultMaxUTF8Bytes,
        includeSections: Bool = true,
        batchActions: [JSONValue]? = nil
    ) async -> View {
        await project(toolName: toolName, source: Source(content), dataRoot: dataRoot, turn: turn,
            originalResultClass: originalResultClass, appDoor: appDoor, inlineLimit: inlineLimit,
            includeSections: includeSections, batchActions: batchActions)
    }

    static func project(toolName: String, source: Source, dataRoot: URL?, turn: Turn,
                        originalResultClass: ChatToolOutcome.ExactResultClass, appDoor: Bool,
                        inlineLimit: Int, includeSections: Bool, batchActions: [JSONValue]? = nil) async -> View {
        var recovery: JSONValue?
        do {
            let redaction = try redact(source)
            let content = redaction.redacted
            guard content.utf8.count > inlineLimit else { return View(content: content, recovery: nil, failed: false) }
            guard let dataRoot else { throw ToolFailureError("The engine's result storage root is unavailable.", effects: .unknown) }
            let parsed = content == redaction.serialized
                ? redaction.redactedValue
                : (source.parsed == nil ? nil : Source(content).parsed)
            let body = RedactedBody(content: content, parsed: parsed)
            let receipt = try await ProviderToolResultRecoveryStore.shared.store(
                redacted: body, toolName: toolName, dataRoot: dataRoot, conversation: ProviderToolResultRecoveryStore.resultOwner(turn: turn),
                originalResultClass: originalResultClass)
            var reference: [String: JSONValue] = [
                "result_handle": .string(receipt.handle), "full_result_retained": .bool(receipt.omittedBytes == 0),
                "original_bytes": .int(Int64(receipt.bytes + receipt.omittedBytes)),
                "omitted_bytes": .int(Int64(receipt.omittedBytes)),
                "retention_limit_bytes": .int(Int64(ProviderToolResultRecoveryStore.maxBodyUTF8Bytes)),
                "next_call": .object(["tool": .string("app"), "input": .object([
                    "action": .string("result.page"), "args": .object([
                        "result_handle": .string(receipt.handle), "page": .int(0), "raw": .bool(true)])])]),
            ]
            reference["saved_result_path"] = .string(receipt.url.path)
            if receipt.omittedBytes > 0 {
                reference["retention_detail"] = .string(
                    "Kept the first \(receipt.bytes) redacted bytes; cut \(receipt.omittedBytes) tail bytes at the retention limit.")
            }
            recovery = .object(reference)
            var metadata: [String: JSONValue] = [
                "provider_projection": .string("bounded_tool_result"),
                "tool": .string(appDoor ? ToolNameAliases.appAction(toolName) ?? toolName : toolName),
                "original_result_class": .string(originalResultClass.rawValue),
                "verification_scope": .string("tool_response_not_external_outcome"),
                "original_characters": .int(Int64(content.count)),
                "retained_bytes": .int(Int64(receipt.bytes)),
                "retention_reason": .string("response_exceeds_inline_limit"),
            ]
            if case .object(let receipt)? = parsed {
                metadata["repeat"] = receipt["repeat"]
                metadata["repeat_note"] = receipt["repeat_note"]
                if includeSections, toolName == "app", receipt["calls"]?.arrayValue != nil,
                   case .array(let notes)? = receipt["observations"] {
                    metadata["observations"] = .array(notes)
                }
            }
            var fields = reference.merging(metadata) { _, field in field }
            if includeSections {
                let steps = receipt.omittedBytes == 0 ? parsed?.objectValue?["receipts"]?.arrayValue : nil
                let overview = steps.flatMap { receipts in batchActions.map { (receipts, $0) } }
                let providerReply: @Sendable ([String: JSONValue]) -> [String: JSONValue] = { [reference, metadata] page in
                    var fields = reference.merging(page) { _, field in field }
                    fields["recovery_tool"] = .string(appDoor ? "app result.page" : "tool_result_page")
                    if appDoor, case .string(let detail)? = fields["detail"] {
                        fields["detail"] = .string(ToolNameAliases.foldedProse(detail))
                    }
                    return fields.merging(metadata) { _, field in field }
                }
                let result = await ProviderToolResultRecoveryStore.shared.page(
                    handle: receipt.handle, page: 0, dataRoot: dataRoot, turn: turn, query: "",
                    pages: ProviderToolResultRecoveryStore.usualSectionPages, includeTextPreviews: true,
                    overview: overview, providerReply: overview == nil && metadata["observations"] == nil ? nil : providerReply)
                guard case .object(let page) = result, ToolResult(result).said("completed") else {
                    return View(content: try result.serialize(pretty: false), recovery: recovery, failed: true)
                }
                fields = providerReply(page)
            }
            var projected = try JSONValue.object(fields).serialize(pretty: false)
            if projected.utf8.count > defaultMaxUTF8Bytes, metadata["observations"] != nil {
                var index = reference.merging(metadata) { _, field in field }
                projected = try JSONValue.object(index).serialize(pretty: false)
                if projected.utf8.count > defaultMaxUTF8Bytes {
                    index["observations"] = nil
                    index["observation_index"] = .string("Read this result_handle with select set to observations, or page the receipt.")
                    projected = try JSONValue.object(index).serialize(pretty: false)
                }
            }
            if projected.utf8.count > defaultMaxUTF8Bytes, var steps = fields["steps"]?.arrayValue {
                var excess = projected.utf8.count - defaultMaxUTF8Bytes
                for key in ["first_item", "summary", "liveItemCount", "count", "has_more", "action"] where excess > 0 {
                    for index in steps.indices.reversed() where excess > 0 {
                        guard case .object(var row) = steps[index], let value = row.removeValue(forKey: key) else { continue }
                        let fieldBytes = try JSONValue.object([key: value]).serialize(pretty: false).utf8.count
                        excess -= fieldBytes - (row.isEmpty ? 2 : 0)
                        steps[index] = .object(row)
                    }
                }
                guard excess <= 0 else {
                    let failure: JSONValue = .object(["status": .string("failed"), "reason": .string("projection_too_large"),
                        "detail": .string("The first page and step verdicts exceed the provider limit. Read each step by section_page."),
                        "steps": .array(steps), "result_handle": .string(receipt.handle), "original_result_class": .string(originalResultClass.rawValue),
                        "next_call": reference["next_call"] ?? .null])
                    return View(content: try failure.serialize(pretty: false), recovery: recovery, failed: true)
                }
                fields["steps"] = .array(steps)
                projected = try JSONValue.object(fields).serialize(pretty: false)
            }
            return View(content: projected, recovery: recovery, failed: false)
        } catch {
            let kept = recovery?.objectValue?["result_handle"]?.stringValue.map {
                " The retained body is at \($0); read app result.page with result_handle:\"\($0)\", raw:true, page:0 and follow next_page."
            } ?? " The body could not be retained."
            return View(content: """
                Result retention/projection failed: \(String(error.localizedDescription.prefix(300))). Original result class: \(originalResultClass.rawValue). \
                No clipped result was delivered.\(kept) Inspect the original dispatch receipt and repair result storage before repeating an action.
                """, recovery: recovery, failed: true)
        }
    }
}
