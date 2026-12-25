import MacNerves
import NativeAgentShared
import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `ProviderToolResultRecoveryStore.swift` | Retained provider results, cache ownership and experience detail horizon |

package actor ProviderToolResultRecoveryStore {
    package static let shared = ProviderToolResultRecoveryStore()

    package static let pageUTF8Bytes = 8_000
    package static let maxBodyUTF8Bytes = 4 * 1024 * 1024

    package static let pageSerializedUTF8Bytes = 10_000

    package struct Receipt: Sendable {
        package let handle: String
        package let url: URL
        package let bytes: Int
        package let omittedBytes: Int
        package let limit: Int
    }

    struct Entry: Sendable {
        let handle: String
        let toolName: String
        let content: Data
        var paths: [ResultReading.Path]?
        let characters: Int
        let conversations: Set<String>
        let omittedBytes: Int
        let originalBytes: Int
        let resultClass: ChatToolOutcome.ExactResultClass
        let pageByteOffsets: [Int]
        let sectionBudget: Int
        let version: JSONValue?
        let whose: JSONValue?
        let source: JSONValue?
        let sectionProjection: [ToolResultSections.Search.Section]
        let textPreviews: [JSONValue]
        let sectionStarts: [Int]
        var search: ToolResultSections.Search?
    }

    var entries: [(url: URL, stamp: SnapshotTailOpLog.FileStamp, entry: Entry)] = []
    private static let cachedEntries = 8
    private var prunedDay: [URL: Date] = [:]

    struct Retention: Sendable {
        let receipt: Receipt
        fileprivate let paths: JSONValue
        fileprivate let content: String
        fileprivate let toolName: String
        fileprivate let originalResultClass: ChatToolOutcome.ExactResultClass
        fileprivate let sectionBudget: Int
    }

    static func prepare(
        redacted: ProviderToolResultPage.RedactedBody,
        toolName: String,
        dataRoot: URL,
        originalResultClass: ChatToolOutcome.ExactResultClass,
        sectionBudget: Int = ToolResultSections.pageBudget,
        keeping: Int = maxBodyUTF8Bytes, paths: [ResultReading.Path] = []
    ) throws -> Retention {
        let root = dataRoot.standardizedFileURL.appendingPathComponent("tool_results", isDirectory: true)
        let data = Data(redacted.content.utf8)
        var head = min(data.count, keeping)
        while head < data.count, data[head] & 0xc0 == 0x80 { head -= 1 }
        let omittedBytes = data.count - head
        let content = omittedBytes == 0 ? redacted.content : String(decoding: data.prefix(head), as: UTF8.self)
            + "\n[Result body cut: kept \(head) bytes; \(omittedBytes) bytes omitted by the \(keeping)-byte retention limit.]"
        let fields = redacted.parsed?.objectValue ?? [:]
        let receipt = if case .string(let id)? = fields["dispatch_receipt_id"] { UUID(uuidString: id) } else { nil as UUID? }
        let source = if case .string(let source)? = fields["dispatch_receipt_source"] { source } else { "" }
        let bodyDigest = SHA256Hex.of(data)
        let sources = JSONValue.array(paths.map(JSONValue.array))
        let identity = paths.isEmpty ? "" : try sources.serializedSHA256()
        let digest = SHA256Hex.of(utf8: "\u{0}\(bodyDigest)\u{0}\(originalResultClass.rawValue)\u{0}\(sectionBudget)\u{0}\(toolName)\(identity)")
        let handle = (source == "detail" ? receipt : nil)
            .map { "receipt-" + $0.uuidString.lowercased() + "." + digest } ?? digest
        let url = root.appendingPathComponent(handle)
        let planned = Receipt(handle: handle, url: url, bytes: head, omittedBytes: omittedBytes, limit: keeping)
        return Retention(receipt: planned, paths: sources, content: content, toolName: toolName,
            originalResultClass: originalResultClass, sectionBudget: sectionBudget)
    }

    func store(_ retention: Retention, conversation: String?) throws {
        let receipt = retention.receipt, url = receipt.url, root = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let day = Calendar.current.startOfDay(for: Date())
        if prunedDay[root] != day {
            do { try cleanupExpired(root: root, now: Date()); prunedDay[root] = day }
            catch { nativeLog("[results] pruning %@ failed: %@", root.path, error.localizedDescription) }
        }

        var conversations = Set(conversation.map { [$0] } ?? [])
        if FileManager.default.fileExists(atPath: url.path) {
            conversations.formUnion(try loadResult(at: url).conversations)
        }
        var fields: [String: JSONValue] = ["content": .string(retention.content), "tool": .string(retention.toolName),
            "conversations": .array(conversations.sorted().map(JSONValue.string)), "omitted_bytes": .int(Int64(receipt.omittedBytes)),
            "original_bytes": .int(Int64(receipt.bytes + receipt.omittedBytes)),
            "original_result_class": .string(retention.originalResultClass.rawValue), "section_budget": .int(Int64(retention.sectionBudget))]
        fields["read_paths"] = retention.paths
        let saved = JSONValue.object(fields)
        try DurableFiles.writeDataAtomicDurable(saved.serializedData(pretty: false), to: url)
        entries.removeAll { $0.url == url }
    }

    func makeEntry(handle: String, content: String, parsed: JSONValue?, toolName: String,
                           originalResultClass: ChatToolOutcome.ExactResultClass, sectionBudget: Int,
                           conversations: Set<String>, omittedBytes: Int, originalBytes: Int) throws -> Entry {
        let fields = parsed?.objectValue ?? [:]

        var pageByteOffsets = [0]
        var byteOffset = 0
        var pageStartByte = 0
        var pageSerializedBytes = 0
        for scalar in content.unicodeScalars {
            let scalarBytes = scalar.utf8.count
            let writtenBytes = scalar.jsonTextBytes
            let overRaw = byteOffset - pageStartByte + scalarBytes > Self.pageUTF8Bytes
            let overSerialized = pageSerializedBytes + writtenBytes > Self.pageSerializedUTF8Bytes
            if byteOffset > pageStartByte, overRaw || overSerialized {
                pageByteOffsets.append(byteOffset)
                pageStartByte = byteOffset
                pageSerializedBytes = 0
            }
            byteOffset += scalarBytes
            pageSerializedBytes += writtenBytes
        }
        if pageByteOffsets.count == 1 || pageByteOffsets.last != byteOffset {
            pageByteOffsets.append(byteOffset)
        }

        let projection = try ToolResultSections.projection(content: content, value: parsed, budget: sectionBudget)
        let version = fields["version"]
        var continues: JSONValue?
        if let answer = [fields["result"]?.objectValue, fields].compactMap({ $0 }).first(where: { $0["has_more"] == .bool(true) }) {
            let origin = (fields["action"]?.stringValue ?? ToolNameAliases.appAction(toolName))?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var named: [JSONValue] = []
            if let origin, case .object(let next)? = answer["next"] {
                named.append(.object(["tool": .string("app"), "input": .object(["action": .string(origin), "args": .object(next)])]))
            }
            let call = (["next_call", "next_read", "read_more"].compactMap { answer[$0] } + named).lazy.compactMap { offered -> JSONValue? in
                guard let origin, case .object(let pointer) = ToolNameAliases.appPointer(offered), pointer["tool"] == .string("app"),
                      let input = pointer["input"]?.objectValue, let id = input["action"]?.stringValue,
                      id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == origin,
                      AppActionBinding.declaredBinding(id)?.readOnly(args: input["args"]?.objectValue ?? [:]) == true else { return nil }
                return .object(["tool": .string("app"), "input": .object(input)])
            }.first
            continues = .object([
                "detail": .string("""
                    These pages hold only the part of its source this answer returned; the source continues past it, and paging never reaches \
                    the rest. \(call == nil ? "Read on through the action that produced it." : "Read on with next_call.")
                    """),
                "next_call": call ?? .null,
            ])
        }
        return Entry(
            handle: handle,
            toolName: toolName,
            content: Data(content.utf8),
            characters: content.count,
            conversations: conversations,
            omittedBytes: omittedBytes,
            originalBytes: originalBytes,
            resultClass: originalResultClass,
            pageByteOffsets: pageByteOffsets,
            sectionBudget: sectionBudget,
            version: version,
            whose: parsed == nil ? .array([.string(WhoseWords.unnamed)]) : fields[WhoseWords.key],
            source: continues,
            sectionProjection: projection.sections,
            textPreviews: projection.textPreviews,
            sectionStarts: projection.pageStarts
        )
    }

    package static let usualSectionPages = Int.max

    static func batchOverview(receipts: [JSONValue], actions: [JSONValue], sections: [ToolResultSections.Search.Section]) -> JSONValue {
        var starts: [Int64: Int] = [:]
        for section in sections {
            guard let path = section.value.objectValue?["path"]?.arrayValue, path.count >= 2,
                  path[0] == .string("receipts"), case .int(let index) = path[1], starts[index] == nil else { continue }
            starts[index] = section.page
        }
        func excerpt(_ text: String, limit: Int) -> JSONValue {
            var bytes = 2
            var cut = text.startIndex
            for index in text.unicodeScalars.indices {
                bytes += text.unicodeScalars[index].jsonTextBytes
                guard bytes <= limit else { return .string(String(text.unicodeScalars[..<cut]) + "…") }
                if bytes <= limit - "…".utf8.count { cut = text.unicodeScalars.index(after: index) }
            }
            return .string(text)
        }
        return .array(receipts.enumerated().map { index, value in
            let fields = value.objectValue ?? [:]
            let answer = ToolResult.stepAnswer(value)
            let findings = answer.objectValue ?? [:]
            var row: [String: JSONValue] = [:]
            if let call = ReceiptSteps.request(fields["step"], in: actions) {
                row["step"] = fields["step"]
                if let label = (call["action"] ?? call["page"])?.stringValue {
                    row["action"] = excerpt(ChatSecretRedactor.redactText(label), limit: 100)
                }
            }
            row["section_page"] = starts[Int64(index)].map { .int(Int64($0)) }
            for key in ["status", "ok", "reason", "error", "count", "live_item_count", "has_more"] {
                let source = ["count", "live_item_count", "has_more"].contains(key) ? findings : fields
                guard let fact = source[key] else { continue }
                switch fact {
                case .int, .bool: row[key] = fact
                case .string(let text): row[key] = excerpt(text, limit: 96)
                default: break
                }
            }
            let detail = findings["detail"]?.objectValue ?? [:]
            if let summary = [findings["summary"], findings["detail"], findings["message"], detail["summary"], findings["title"], findings["text"], answer]
                .compactMap({ $0?.stringValue }).first(where: { !$0.isEmpty }) {
                row["summary"] = excerpt(summary, limit: 220)
            }
            if let first = (findings["items"] ?? findings["hits"] ?? findings["contacts"])?.arrayValue?.first?.objectValue,
               let name = (first["title"] ?? first["name"] ?? first["summary"])?.stringValue {
                row["first_item"] = excerpt(name, limit: 100)
            }
            return .object(row)
        })
    }

    private func loadResult(at url: URL) throws -> (
        content: String, tool: String, resultClass: ChatToolOutcome.ExactResultClass,
        conversations: Set<String>, omittedBytes: Int, originalBytes: Int, sectionBudget: Int, paths: [ResultReading.Path]?
    ) {
        let saved = try JSONValue.parse(Data(contentsOf: url)).objectValue
        guard let content = saved?["content"]?.stringValue, let tool = saved?["tool"]?.stringValue,
              let result = saved?["original_result_class"]?.stringValue,
              let resultClass = ChatToolOutcome.ExactResultClass(rawValue: result),
              case .array(let conversations)? = saved?["conversations"], conversations.allSatisfy({ $0.stringValue != nil }),
              case .int(let omitted)? = saved?["omitted_bytes"], let omittedBytes = Int(exactly: omitted), omittedBytes >= 0,
              case .int(let original)? = saved?["original_bytes"], let originalBytes = Int(exactly: original), originalBytes >= omittedBytes,
              case .int(let budget)? = saved?["section_budget"], let sectionBudget = Int(exactly: budget), sectionBudget > 0
        else { throw CocoaError(.fileReadCorruptFile) }
        let rows = saved?["read_paths"]?.arrayValue
        let paths = rows?.compactMap(\.arrayValue)
        return (content, tool, resultClass, Set(conversations.compactMap(\.stringValue)), omittedBytes, originalBytes, sectionBudget,
                paths?.count == rows?.count ? paths : nil)
    }

    func loadEntry(handle: String, url: URL) throws -> Entry {
        let saved = try loadResult(at: url)
        var entry = try makeEntry(handle: handle, content: saved.content, parsed: try? JSONValue.parse(Data(saved.content.utf8)),
            toolName: saved.tool, originalResultClass: saved.resultClass, sectionBudget: saved.sectionBudget,
            conversations: saved.conversations, omittedBytes: saved.omittedBytes, originalBytes: saved.originalBytes)
        entry.paths = saved.paths
        return entry
    }

    func validHandle(_ handle: String) -> Bool {
        handle.range(of: "^(receipt-[0-9a-f-]{36}\\.)?[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    package static func resultOwner(turn: Turn) -> String? {
        if let session = ChatToolSessionInjection.currentSession(turn: turn) { return session }
        let id = turn.id.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : "turn:" + id
    }

    func mayRead(conversations: Set<String>, turn: Turn) -> Bool {
        !turn.untrustedSteering
            || Self.resultOwner(turn: turn).map { conversations.contains($0) } == true
    }

    func rest() {
        entries.removeAll()
    }

    func cache(_ entry: Entry, at key: URL, stamp: SnapshotTailOpLog.FileStamp) {
        guard !MemoryPressureSense.isShort else { return }
        entries.append((key, stamp, entry))
        if entries.count > Self.cachedEntries { entries.removeFirst() }
    }

    private func cleanupExpired(root: URL, now: Date) throws {
        let cutoff = now.addingTimeInterval(-ExperienceStore.detailHorizon)
        let urls = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        for url in urls where validHandle(url.lastPathComponent) || Self.isPicture(url.lastPathComponent) {
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            guard let modified = values.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
            if modified < cutoff {
                try FileManager.default.removeItem(at: url)
                entries.removeAll { $0.url == url }
            }
        }
    }

}
