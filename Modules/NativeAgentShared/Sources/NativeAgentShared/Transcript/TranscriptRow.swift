import Foundation
// Blueprint: | `TranscriptRow.swift` | The row a conversation's face is built from, the same on the Mac and the iPhone, and its groups: tool runs, mirrored cards, replies, the reply that hosts a run's cards, and the window of latest rows a reader holds |

public protocol TranscriptRow: Sendable, Equatable {
    var id: String { get }
    var role: String { get }
    var content: String { get }
    var createdAt: String { get }
    var runId: String? { get }
    var source: String? { get }
    var metadata: ChatMessageMetadata? { get }
    var standsAlone: Bool { get }
}

extension TranscriptRow {
    public var standsAlone: Bool { metadata?.interactionMirror != nil }
}

extension ChatMessageRecord: TranscriptRow {}

public struct TranscriptGroup<Row: TranscriptRow>: Identifiable, Sendable, Equatable {
    public var id: String
    public var messages: [Row]
    public var isToolGroup: Bool

    public init(id: String, messages: [Row], isToolGroup: Bool) {
        (self.id, self.messages, self.isToolGroup) = (id, messages, isToolGroup)
    }
}

public enum TranscriptGrouping {
    public static let quietGap: TimeInterval = 60 * 60

    public static func groups<Row: TranscriptRow>(_ rows: some Sequence<Row>) -> [TranscriptGroup<Row>] {
        var result: [TranscriptGroup<Row>] = []
        var toolRun: [Row] = []
        func flushTools() {
            guard let first = toolRun.first else { return }
            result.append(TranscriptGroup(id: "toolrun-" + first.id, messages: toolRun, isToolGroup: true))
            toolRun = []
        }
        for row in rows {
            if row.role == "system" && row.content.hasPrefix("[tool:") { continue }
            if row.standsAlone {
                flushTools()
                result.append(TranscriptGroup(id: row.id, messages: [row], isToolGroup: true))
            } else if row.role == "tool" {
                toolRun.append(row)
            } else {
                flushTools()
                result.append(TranscriptGroup(id: row.id, messages: [row], isToolGroup: false))
            }
        }
        flushTools()
        return result
    }

    public static func cardHosts<Row: TranscriptRow>(_ groups: some RandomAccessCollection<TranscriptGroup<Row>>) -> [String: [String]] {
        var hosts: [String: [String]] = [:]
        var index = groups.startIndex
        while index != groups.endIndex {
            let next = groups.index(after: index)
            defer { index = next }
            guard groups[index].isToolGroup, next != groups.endIndex else { continue }
            let following = groups[next]
            guard !following.isToolGroup, let reply = following.messages.first, reply.role == "assistant",
                  readableText(reply.content).contains(where: { !$0.isWhitespace }) else { continue }
            hosts[reply.id, default: []] += groups[index].messages.filter { !$0.standsAlone }.map(\.id)
        }
        return hosts
    }

    public static func windowStart<Row: TranscriptRow>(_ rows: [Row], limit: Int, anchors: [String?]) -> Int {
        var start = max(0, rows.count - limit)
        for case let anchor? in anchors where start > 0 {
            if let index = rows.lastIndex(where: { $0.id == anchor }) { start = min(start, index) }
        }
        return start
    }

    public static func runStart<Row: TranscriptRow>(_ rows: [Row], at index: Int) -> Int {
        guard rows.indices.contains(index) else { return index }
        return runs(index..<index, of: rows.count) { inRun(rows[$0]) }.lowerBound
    }

    public static func inRun(_ row: some TranscriptRow) -> Bool {
        (row.role == "system" && row.content.hasPrefix("[tool:")) || (row.role == "tool" && !row.standsAlone)
    }

    public static func runs(_ range: Range<Int>, of count: Int, _ inRun: (Int) -> Bool) -> Range<Int> {
        var start = range.lowerBound, end = range.upperBound
        if start < count, inRun(start) { while start > 0, inRun(start - 1) { start -= 1 } }
        while end > start, end < count, inRun(end - 1) { end += 1 }
        return start..<end
    }

    public static func readableText(_ content: String) -> String {
        guard content.contains("<tool_use") else { return content }
        var visible = ""
        var rest = Substring(content)
        while let open = rest.range(of: "<tool_use") {
            visible += rest[rest.startIndex..<open.lowerBound]
            let after = rest[open.upperBound...]
            if let close = jsonFramedClose(after) ?? after.range(of: "</tool_use>") {
                rest = after[close.upperBound...]
            } else if let end = after.range(of: ">") {
                rest = after[end.upperBound...]
            } else {
                rest = after[after.endIndex...]
            }
        }
        visible += rest
        return visible
    }

    private static func jsonFramedClose(_ after: Substring) -> Range<String.Index>? {
        guard let tag = after.range(of: ">") else { return nil }
        let body = after[tag.upperBound...]
        guard case .closed(_, let closer?)? = JSONByteScanner.objectRead(body, closers: ["</tool_use>"]) else { return nil }
        let units = body.utf16
        let lower = units.index(units.startIndex, offsetBy: closer.lowerBound)
        let upper = units.index(units.startIndex, offsetBy: closer.upperBound)
        guard after.range(of: "</tool_use>")?.lowerBound != lower,
              (try? JSONSerialization.jsonObject(with: Data(body[..<lower].utf8))) is [String: Any] else { return nil }
        return lower..<upper
    }
}
