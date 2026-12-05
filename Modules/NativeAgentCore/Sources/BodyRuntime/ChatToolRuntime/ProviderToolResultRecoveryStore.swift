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
    /// No common upstream result cap exists; keep this head and explicitly name any omitted tail.
    package static let maxBodyUTF8Bytes = 4 * 1024 * 1024

    /// Bound pages by raw and serialized bytes, leaving envelope space below the projection ceiling.
    package static let pageSerializedUTF8Bytes = 10_000

    /// Bytes one scalar costs INSIDE a serialized JSON string, matching `JSONValue.encodeString` exactly.
    package static func jsonEscapedByteCount(_ v: UInt32) -> Int {
        switch v {
        case 0x22, 0x5C, 0x08, 0x09, 0x0A, 0x0C, 0x0D: return 2
        default:
            if v < 0x20 { return 6 }
            if v < 0x7F { return 1 }
            if v <= 0xFFFF { return 6 }
            return 12
        }
    }
    package struct Receipt: Sendable {
        package let handle: String
        package let url: URL
        package let pageCount: Int
        package let characters: Int
        package let bytes: Int
        package let omittedBytes: Int
        package let resultClass: ChatToolOutcome.ExactResultClass
        package let textPreviews: [JSONValue]
    }

    struct Entry: Sendable {
        let handle: String
        let toolName: String
        let content: Data
        let characters: Int
        let conversations: Set<String>
        let omittedBytes: Int
        let originalBytes: Int
        let resultClass: ChatToolOutcome.ExactResultClass
        let pageByteOffsets: [Int]
        let sectionBudget: Int
        let version: JSONValue?
        let source: JSONValue?
        let sectionProjection: [(value: JSONValue, text: String, bytes: Int)]
        let textPreviews: [JSONValue]
        var sectionPages: (query: String, pages: [[JSONValue]], counts: [Int])?
        var search: ToolResultSections.Search?
    }

    var entries: [URL: Entry] = [:]
    var entryStamps: [URL: SnapshotTailOpLog.FileStamp] = [:]
    private var cacheOrder: [URL] = []
    private static let cachedEntries = 8
    private var prunedDay: [URL: Date] = [:]
    struct ReadCursor {
        let handle: String
        let nextPage: Int?
        let query: String?
    }
    var readCursors: [String: ReadCursor] = [:]

    package func store(
        redacted: ProviderToolResultPage.RedactedBody,
        toolName: String,
        dataRoot: URL,
        conversation: String?,
        originalResultClass: ChatToolOutcome.ExactResultClass,
        sectionBudget: Int = ToolResultSections.pageBudget
    ) throws -> Receipt {
        let root = dataRoot.standardizedFileURL.appendingPathComponent("tool_results", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let day = Calendar.current.startOfDay(for: Date())
        if prunedDay[root] != day {
            // A prune that fails is tried again on the next store; it never costs this result its retention.
            do { try cleanupExpired(root: root, now: Date()); prunedDay[root] = day }
            catch { nativeLog("[results] pruning %@ failed: %@", root.path, error.localizedDescription) }
        }

        let data = Data(redacted.content.utf8)
        var head = min(data.count, Self.maxBodyUTF8Bytes)
        while String(data: data.prefix(head), encoding: .utf8) == nil { head -= 1 }
        let omittedBytes = data.count - head
        let content = omittedBytes == 0 ? redacted.content : String(decoding: data.prefix(head), as: UTF8.self)
            + "\n[Result body cut: kept \(head) bytes; \(omittedBytes) bytes omitted by the \(Self.maxBodyUTF8Bytes)-byte retention limit.]"
        let parsed: JSONValue? = omittedBytes == 0 ? redacted.parsed : nil
        let fields = redacted.parsed?.objectValue ?? [:]
        let receipt = if case .string(let id)? = fields["dispatch_receipt_id"] { UUID(uuidString: id) } else { nil as UUID? }
        let source = if case .string(let source)? = fields["dispatch_receipt_source"] { source } else { "" }
        // The same receipt can have distinct redacted views. Never overwrite bytes already promised by another view's handle.
        let digest = SHA256Hex.of(Data((toolName + "\u{0}" + content).utf8))
        let handle = (source == "detail" ? receipt : nil)
            .map { "receipt-" + $0.uuidString.lowercased() + "." + digest } ?? digest
        let url = root.appendingPathComponent(handle)
        var conversations = Set(conversation.map { [$0] } ?? [])
        if FileManager.default.fileExists(atPath: url.path) {
            conversations.formUnion(try loadEntry(handle: handle, url: url).conversations)
        }
        let entry = try makeEntry(handle: handle, content: content, parsed: parsed, toolName: toolName,
            originalResultClass: originalResultClass, sectionBudget: sectionBudget, conversations: conversations,
            omittedBytes: omittedBytes, originalBytes: data.count)
        let saved: JSONValue = .object(["content": .string(content), "tool": .string(toolName),
            "conversations": .array(conversations.sorted().map(JSONValue.string)), "omitted_bytes": .int(Int64(omittedBytes)),
            "original_bytes": .int(Int64(data.count)),
            "original_result_class": .string(originalResultClass.rawValue), "section_budget": .int(Int64(sectionBudget))])
        try SwiftNativePersistenceCore.writeDataAtomicDurable(Data(try saved.serialize(pretty: false).utf8), to: url)
        invalidateCache(at: url)
        return Receipt(handle: entry.handle, url: url, pageCount: entry.pageByteOffsets.count - 1,
            characters: entry.characters, bytes: head, omittedBytes: omittedBytes, resultClass: entry.resultClass,
            textPreviews: entry.textPreviews)
    }

    private func makeEntry(handle: String, content: String, parsed: JSONValue?, toolName: String,
                           originalResultClass: ChatToolOutcome.ExactResultClass, sectionBudget: Int,
                           conversations: Set<String>, omittedBytes: Int, originalBytes: Int) throws -> Entry {
        let fields = parsed?.objectValue ?? [:]

        // Build valid Unicode-scalar byte boundaries once. Bounding bytes (not grapheme count) prevents a pathological combining sequence from becoming an
        // unexpectedly huge provider page.
        var pageByteOffsets = [0]
        var byteOffset = 0
        var pageStartByte = 0
        var pageSerializedBytes = 0
        for scalar in content.unicodeScalars {
            let value = scalar.value
            let scalarBytes = value <= 0x7F ? 1 : value <= 0x7FF ? 2 : value <= 0xFFFF ? 3 : 4
            let escapedBytes = Self.jsonEscapedByteCount(value)
            let overRaw = byteOffset - pageStartByte + scalarBytes > Self.pageUTF8Bytes
            let overSerialized = pageSerializedBytes + escapedBytes > Self.pageSerializedUTF8Bytes
            if byteOffset > pageStartByte, overRaw || overSerialized {
                pageByteOffsets.append(byteOffset)
                pageStartByte = byteOffset
                pageSerializedBytes = 0
            }
            byteOffset += scalarBytes
            pageSerializedBytes += escapedBytes
        }
        // Retain an empty page at [0, 0] so empty output remains readable.
        if pageByteOffsets.count == 1 || pageByteOffsets.last != byteOffset {
            pageByteOffsets.append(byteOffset)
        }

        let projection = try ToolResultSections.projection(content: content, value: parsed, budget: sectionBudget)
        let version = fields["version"]
        // An answer that said its source has more keeps that call beside every page: paging the answer never reaches the rest of the source.
        // Only an action of the app's own door is named: its next is that action's whole argument set, which another tool's cursor is not.
        var continues: JSONValue?
        if let action = fields["action"],
           let answer = [fields["result"]?.objectValue, fields].compactMap({ $0 }).first(where: { $0["has_more"] == .bool(true) }),
           case .object(let next)? = answer["next"] {
            let input: JSONValue = .object(["action": action, "args": .object(next)])
            continues = .object([
                "detail": .string("""
                    These pages hold only the part of its source this answer returned; the source continues past it, and paging never reaches \
                    the rest. Read on with next_call.
                    """),
                "next_call": .object(["tool": .string("app"), "input": input]),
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
            source: continues,
            sectionProjection: projection.sections,
            textPreviews: projection.textPreviews
        )
    }

    /// A read with no `pages` joins as many as one answer holds; the joiner's measure of the answer is what stops it.
    package static let usualSectionPages = Int.max

    static func batchOverview(receipts: [JSONValue], actions: [JSONValue], pages: [[JSONValue]]) -> JSONValue {
        var starts: [Int64: Int] = [:]
        for (page, sections) in pages.enumerated() {
            for section in sections {
                guard let path = section.objectValue?["path"]?.arrayValue, path.count >= 2,
                      path[0] == .string("receipts"), case .int(let index) = path[1], starts[index] == nil else { continue }
                starts[index] = page
            }
        }
        func excerpt(_ text: String, limit: Int) -> JSONValue {
            var bytes = 2
            var cut = text.startIndex
            for index in text.unicodeScalars.indices {
                let scalar = text.unicodeScalars[index]
                bytes += Self.jsonEscapedByteCount(scalar.value)
                guard bytes <= limit else { return .string(String(text.unicodeScalars[..<cut]) + "…") }
                if bytes <= limit - Self.jsonEscapedByteCount(0x2026) { cut = text.unicodeScalars.index(after: index) }
            }
            return .string(text)
        }
        return .array(receipts.enumerated().map { index, value in
            let fields = value.objectValue ?? [:]
            let answer = ToolResult.stepAnswer(value)
            let findings = answer.objectValue ?? [:]
            let step = fields["step"]?.integerValue.flatMap(Int.init(exactly:)) ?? (receipts.count == actions.count ? index + 1 : nil)
            var row: [String: JSONValue] = [:]
            if let step, step > 0, step <= actions.count {
                row["step"] = .int(Int64(step))
                let call = actions[step - 1].objectValue ?? [:]
                if let label = (call["action"] ?? call["page"])?.stringValue {
                    row["action"] = excerpt(ChatSecretRedactor.redactText(label), limit: 100)
                }
            }
            row["section_page"] = starts[Int64(index)].map { .int(Int64($0)) }
            for key in ["status", "ok", "reason", "error", "count", "liveItemCount", "has_more"] {
                let source = ["count", "liveItemCount", "has_more"].contains(key) ? findings : fields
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

    func loadEntry(handle: String, url: URL) throws -> Entry {
        let saved = try JSONValue.parse(Data(contentsOf: url)).objectValue
        guard let content = saved?["content"]?.stringValue, let tool = saved?["tool"]?.stringValue,
              let result = saved?["original_result_class"]?.stringValue,
              let resultClass = ChatToolOutcome.ExactResultClass(rawValue: result),
              case .array(let conversations)? = saved?["conversations"], conversations.allSatisfy({ $0.stringValue != nil }),
              case .int(let omitted)? = saved?["omitted_bytes"], let omittedBytes = Int(exactly: omitted), omittedBytes >= 0,
              case .int(let original)? = saved?["original_bytes"], let originalBytes = Int(exactly: original), originalBytes >= omittedBytes,
              case .int(let budget)? = saved?["section_budget"], let sectionBudget = Int(exactly: budget), sectionBudget > 0
        else { throw CocoaError(.fileReadCorruptFile) }
        return try makeEntry(handle: handle, content: content, parsed: try? JSONValue.parse(Data(content.utf8)),
            toolName: tool, originalResultClass: resultClass, sectionBudget: sectionBudget,
            conversations: Set(conversations.compactMap(\.stringValue)), omittedBytes: omittedBytes, originalBytes: originalBytes)
    }

    /// A reference alone proves nothing: open the saved body, even if a paging entry is already cached.
    package func wholeBodyAvailable(handle: String, dataRoot: URL, turn: Turn) -> Bool {
        guard validHandle(handle), let entry = try? loadEntry(handle: handle,
            url: dataRoot.standardizedFileURL.appendingPathComponent("tool_results/" + handle)) else { return false }
        return entry.omittedBytes == 0 && mayRead(entry, turn: turn)
    }

    func validHandle(_ handle: String) -> Bool {
        handle.range(of: "^(receipt-[0-9a-f-]{36}\\.)?[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    package static func resultOwner(turn: Turn) -> String? {
        if let session = ChatToolSessionInjection.currentSession(turn: turn) { return session }
        let id = turn.id.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : "turn:" + id
    }

    func mayRead(_ entry: Entry, turn: Turn) -> Bool {
        !turn.untrustedSteering
            || Self.resultOwner(turn: turn).map { entry.conversations.contains($0) } == true
    }

    func invalidateCache(at key: URL) {
        entries.removeValue(forKey: key)
        entryStamps.removeValue(forKey: key)
        cacheOrder.removeAll { $0 == key }
    }

    func cache(_ entry: Entry, at key: URL, stamp: SnapshotTailOpLog.FileStamp?) {
        entries[key] = entry
        if case .present = stamp { entryStamps[key] = stamp } else { entryStamps.removeValue(forKey: key) }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > Self.cachedEntries {
            let evicted = cacheOrder.removeFirst()
            entries.removeValue(forKey: evicted)
            entryStamps.removeValue(forKey: evicted)
        }
    }

    private func cleanupExpired(root: URL, now: Date) throws {
        let cutoff = now.addingTimeInterval(-ExperienceStore.detailHorizon)
        let urls = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        for url in urls {
            let modified = try url.resourceValues(
                forKeys: [.contentModificationDateKey]
            ).contentModificationDate
            guard let modified else { throw CocoaError(.fileReadUnknown) }
            if modified < cutoff {
                try FileManager.default.removeItem(at: url)
                invalidateCache(at: url)
                for turn in readCursors.keys.filter({ readCursors[$0]?.handle == url.lastPathComponent }) { readCursors.removeValue(forKey: turn) }
            }
        }
    }

}
