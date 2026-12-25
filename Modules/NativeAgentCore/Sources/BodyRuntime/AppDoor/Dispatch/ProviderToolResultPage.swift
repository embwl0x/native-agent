import MacNerves
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ProviderToolResultPage.swift` | Prepare redacted provider pages and exact pointers before retaining the results chosen for the request |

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
        let content: String
        let parsed: JSONValue?

        init(receipt: JSONValue) throws {
            if case .string(let words) = receipt {
                self = Source(words)
            } else {
                content = try receipt.receiptText(first: ActCame.key)
                parsed = receipt
            }
        }

        init(_ content: String) {
            self.content = content
            parsed = try? JSONValue.parse(Data(content.utf8))
        }
    }

    private typealias Redaction = (redacted: String, redactedValue: JSONValue?)

    private static func redact(_ source: Source, of call: (name: String, input: [String: JSONValue])? = nil, compact: Bool = false) throws -> Redaction {
        let redactedValue = source.parsed.map { ChatToolJSONRedaction.redactedAnswer($0, tool: call?.name ?? "", input: call?.input ?? [:]) }
        let serialized = try redactedValue?.receiptText(first: ActCame.key, compact: compact) ?? source.content
        let redacted = ChatSecretRedactor.redactText(serialized)
        let parsed = redacted == serialized ? redactedValue : (source.parsed == nil ? nil : Source(redacted).parsed)
        return (redacted, parsed)
    }

    package static func redactedText(_ content: String) throws -> String {
        try redact(Source(content)).redacted
    }

    package struct View: Sendable {
        package let content: String
        package let recovery: JSONValue?
        package let failed: Bool
    }

    private static func rawPage(_ handle: String) -> JSONValue {
        .object(["tool": .string("app"), "input": .object([
            "action": .string("result.page"), "args": .object([
                "result_handle": .string(handle), "page": .int(0), "raw": .bool(true)])])])
    }

    private static func reference(to receipt: ProviderToolResultRecoveryStore.Receipt) -> [String: JSONValue] {
        var reference: [String: JSONValue] = [
            "result_handle": .string(receipt.handle), "full_result_retained": .bool(receipt.omittedBytes == 0),
            "original_bytes": .int(Int64(receipt.bytes + receipt.omittedBytes)),
            "omitted_bytes": .int(Int64(receipt.omittedBytes)),
            "retention_limit_bytes": .int(Int64(receipt.limit)),
            "next_call": rawPage(receipt.handle),
            "saved_result_path": .string(receipt.url.path),
        ]
        if receipt.omittedBytes > 0 {
            reference["retention_detail"] = .string(
                "Kept the first \(receipt.bytes) redacted bytes; cut \(receipt.omittedBytes) tail bytes at the retention limit.")
        }
        return reference
    }

    private static func metadata(of receipt: ProviderToolResultRecoveryStore.Receipt, toolName: String, characters: Int,
                                 resultClass: ChatToolOutcome.ExactResultClass, appDoor: Bool) -> [String: JSONValue] {
        [
            "provider_projection": .string("bounded_tool_result"),
            "tool": .string(appDoor ? ToolNameAliases.appAction(toolName) ?? toolName : toolName),
            "original_result_class": .string(resultClass.rawValue),
            "verification_scope": .string("tool_response_not_external_outcome"),
            "original_characters": .int(Int64(characters)),
            "retained_bytes": .int(Int64(receipt.bytes)),
            "retention_reason": .string("response_exceeds_inline_limit"),
        ]
    }

    private static let handleFields: Set<String> = [
        "result_handle", "full_result_retained", "original_bytes", "omitted_bytes", "retention_limit_bytes", "saved_result_path",
        "retention_detail", "provider_projection", "tool", "original_result_class", "original_status", "verification_scope",
        "original_characters", "retained_bytes", "retention_reason",
    ]

    private static func handle(of body: String) -> String? {
        guard body.contains("\"provider_projection\""), let fields = (try? JSONValue.parse(Data(body.utf8)))?.objectValue,
              fields["provider_projection"] != nil, let handle = fields["result_handle"]?.stringValue else { return nil }
        var held = fields.filter { handleFields.contains($0.key) }
        held["next_call"] = rawPage(handle)
        return try? JSONValue.object(held).receiptText()
    }

    private static func smallestHandleBytes(dataRoot: URL) -> Int {
        let handle = String(repeating: "0", count: 64)
        let url = dataRoot.standardizedFileURL.appendingPathComponent("tool_results", isDirectory: true).appendingPathComponent(handle)
        let receipt = ProviderToolResultRecoveryStore.Receipt(handle: handle, url: url, bytes: 0, omittedBytes: 0, limit: ProviderToolResultRecoveryStore.maxBodyUTF8Bytes)
        let fields = reference(to: receipt).merging(metadata(of: receipt, toolName: "tool_result", characters: 0, resultClass: .unknown,
                                                             appDoor: true)) { _, field in field }
        return (try? JSONValue.object(fields).receiptText().utf8.count) ?? 0
    }

    struct Pointer: Sendable {
        let words: String
        let retention: ProviderToolResultRecoveryStore.Retention?

        func save(for turn: Turn) async throws {
            if let retention {
                try await ProviderToolResultRecoveryStore.shared.store(retention,
                    conversation: ProviderToolResultRecoveryStore.resultOwner(turn: turn))
            }
        }
    }

    static func pointer(for body: String, dataRoot: URL, paths: @autoclosure () -> [ResultReading.Path]) throws -> Pointer? {
        if let held = handle(of: body) {
            return held.count < body.count ? Pointer(words: held, retention: nil) : nil
        }
        guard body.utf8.count > smallestHandleBytes(dataRoot: dataRoot) else { return nil }
        let source = Source(body)
        let (retention, _, metadata) = try prepare(redaction: redact(source, compact: true), toolName: "tool_result",
            dataRoot: dataRoot, originalResultClass: .unknown, appDoor: true, includeSections: false,
            keeping: ProviderToolResultRecoveryStore.maxBodyUTF8Bytes, paths: paths())
        let fields = reference(to: retention.receipt).merging(metadata) { _, field in field }
        let words = try JSONValue.object(fields).receiptText()
        return words.count < body.count ? Pointer(words: words, retention: retention) : nil
    }

    static func retain(_ result: JSONValue, tool: String, root: URL, owner: String?) async throws -> ProviderToolResultRecoveryStore.Receipt {
        let safe = try redact(Source(receipt: result), of: (tool, [:]), compact: true)
        let body = RedactedBody(content: safe.redacted, parsed: safe.redactedValue)
        let kept = try ProviderToolResultRecoveryStore.prepare(redacted: body, toolName: tool, dataRoot: root,
            originalResultClass: ChatToolOutcome.exactResultClass(result))
        try await ProviderToolResultRecoveryStore.shared.store(kept, conversation: owner)
        return kept.receipt
    }

    private static func prepare(redaction: Redaction,
                                toolName: String, dataRoot: URL, originalResultClass: ChatToolOutcome.ExactResultClass,
                                appDoor: Bool, includeSections: Bool, keeping: Int, paths: [ResultReading.Path] = [])
        throws -> (ProviderToolResultRecoveryStore.Retention, JSONValue?, [String: JSONValue]) {
        let content = redaction.redacted
        let parsed = redaction.redactedValue
        let body = RedactedBody(content: content, parsed: parsed)
        let retention = try ProviderToolResultRecoveryStore.prepare(redacted: body, toolName: toolName,
            dataRoot: dataRoot, originalResultClass: originalResultClass, keeping: keeping, paths: paths)
        var metadata = Self.metadata(of: retention.receipt, toolName: toolName, characters: content.count, resultClass: originalResultClass, appDoor: appDoor)
        if case .object(let receipt)? = parsed {
            let answer = ToolResult(ToolResult.stepAnswer(.object(receipt)))
            if case .underWay = answer.activityVerdict { metadata["original_status"] = answer.status.map(JSONValue.string) }
            for key in [WhoseWords.key, WhoseWords.sightKey] { metadata[key] = receipt[key] }
            metadata["repeat"] = receipt["repeat"]
            metadata["repeat_note"] = receipt["repeat_note"]
            if includeSections, toolName == "app", receipt["calls"]?.arrayValue != nil,
               case .array(let notes)? = receipt["observations"] {
                metadata["observations"] = .array(notes)
            }
        }
        return (retention, parsed, metadata)
    }

    private static func webOpening(_ body: JSONValue?, action: JSONValue?) -> [String: JSONValue]? {
        guard let fields = body?.objectValue, (fields["action"] ?? action) == .string("web.read"),
              fields["selection"]?.objectValue?["mode"] == .string("whole"), fields["used_browser"] == nil,
              let coverage = fields["coverage"]?.objectValue, let text = fields["text"]?.stringValue,
              text.utf8.count > 6_000 else { return nil }
        let leading = coverage["reading_order"]?.arrayValue?.first?.objectValue
        let main = leading?["part"] == .string("main_region") ? leading?["characters"]?.strictInt : nil
        var opening = text.prefix(min(2_800, max(0, main ?? 2_800)))
        var remaining = 4_000
        for index in opening.indices {
            remaining -= opening[index].unicodeScalars.reduce(0) { $0 + $1.jsonTextBytes }
            if remaining < 0 { opening = opening[..<index]; break }
        }
        if let end = opening.lastIndex(where: \.isNewline), opening[..<end].count >= 1_400 { opening = opening[..<end] }
        var view = fields.filter { ["status", "reason", "title", "url", "receipt_retention", "sense_place",
                                    "sense_provenance", "untrusted_remote_data", "source_boundary"].contains($0.key) }
        if let receipt = fields["source_receipt"]?.objectValue {
            view["source_receipt"] = .object(receipt.filter { $0.key == "path" || $0.key == "source_id" })
        }
        view["coverage"] = .object(coverage.filter { ["final_url", "reading_order", "extracted_characters", "complete",
            "extraction_status", "response_complete", "body_truncated", "text_truncated", "pdf_pages"].contains($0.key) })
        view["text"] = .string(String(opening))
        view["selection"] = .object(["mode": .string("opening"), "whole_text_returned": .bool(false),
            "returned_characters": .int(Int64(opening.count)),
            "note": .string("Opening only. next_call pages this result. web.read with source_id and find searches this edition.")])
        return view
    }

    @concurrent
    static func project(toolName: String, source: Source, dataRoot: URL?, turn: Turn,
                        originalResultClass: ChatToolOutcome.ExactResultClass, appDoor: Bool,
                        inlineLimit: Int = defaultMaxUTF8Bytes, includeSections: Bool = true,
                        call: (name: String, input: [String: JSONValue])? = nil,
                        batchActions: [JSONValue]? = nil, receipt original: JSONValue? = nil,
                        keeping: Int = ProviderToolResultRecoveryStore.maxBodyUTF8Bytes) async -> View {
        var recovery: JSONValue?
        do {
            let redaction = try redact(source, of: call, compact: includeSections)
            let content = redaction.redacted
            guard content.utf8.count > inlineLimit else { return View(content: content, recovery: nil, failed: false) }
            let opening = includeSections ? webOpening(redaction.redactedValue, action: call?.input["action"]) : nil
            guard let dataRoot else { throw ToolFailureError("The engine's result storage root is unavailable.", effects: .unknown) }
            var paths: [ResultReading.Path] = []
            if let call, let original {
                paths = ResultReading.sources(original, name: call.name, input: call.input, turn: turn).words
            }
            let (retention, parsed, metadata) = try prepare(redaction: redaction, toolName: toolName, dataRoot: dataRoot,
                originalResultClass: originalResultClass, appDoor: appDoor, includeSections: includeSections, keeping: keeping, paths: paths)
            try await ProviderToolResultRecoveryStore.shared.store(retention,
                conversation: ProviderToolResultRecoveryStore.resultOwner(turn: turn))
            let receipt = retention.receipt
            let reference = Self.reference(to: receipt)
            recovery = .object(reference)
            var fields = reference.merging(metadata) { _, field in field }
            if var opening {
                opening["retention_reason"] = .string("web_opening")
                opening["next_call"] = .object(["tool": .string("app"), "input": .object(["action": .string("result.page"),
                    "args": .object(["result_handle": .string(receipt.handle), "page": .int(0), "pages": .int(1)])])])
                fields.merge(opening) { _, value in value }
            } else if includeSections {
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
                    return View(content: try result.receiptText(), recovery: recovery, failed: true)
                }
                fields = providerReply(page)
            }
            var projected = try JSONValue.object(fields).receiptText(compact: includeSections)
            if projected.utf8.count > defaultMaxUTF8Bytes, metadata["observations"] != nil {
                var index = reference.merging(metadata) { _, field in field }
                projected = try JSONValue.object(index).receiptText()
                if projected.utf8.count > defaultMaxUTF8Bytes {
                    index["observations"] = nil
                    index["observation_index"] = .string("Read this result_handle with select set to observations, or page the receipt.")
                    projected = try JSONValue.object(index).receiptText()
                }
            }
            if projected.utf8.count > defaultMaxUTF8Bytes, var steps = fields["steps"]?.arrayValue {
                var excess = projected.utf8.count - defaultMaxUTF8Bytes
                for key in ["first_item", "summary", "live_item_count", "count", "has_more", "action"] where excess > 0 {
                    for index in steps.indices.reversed() where excess > 0 {
                        guard case .object(var row) = steps[index], let value = row.removeValue(forKey: key) else { continue }
                        let fieldBytes = try JSONValue.object([key: value]).receiptText().utf8.count
                        excess -= fieldBytes - (row.isEmpty ? 2 : 1)
                        steps[index] = .object(row)
                    }
                }
                guard excess <= 0 else {
                    let failure: JSONValue = .object(["status": .string("failed"), "reason": .string("projection_too_large"),
                        "detail": .string("The first page and step verdicts exceed the provider limit. Read each step by section_page."),
                        "steps": .array(steps), "result_handle": .string(receipt.handle), "original_result_class": .string(originalResultClass.rawValue),
                        "next_call": reference["next_call"] ?? .null])
                    return View(content: try failure.receiptText(), recovery: recovery, failed: true)
                }
                fields["steps"] = .array(steps)
                projected = try JSONValue.object(fields).receiptText()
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
