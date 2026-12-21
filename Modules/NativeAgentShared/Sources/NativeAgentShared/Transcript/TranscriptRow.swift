import Foundation
// Blueprint: | `TranscriptRow.swift` | The row a conversation's face is built from, the same on the Mac and the iPhone, and its groups: tool runs, mirrored cards, replies, quiet gaps, the reply that hosts a run's cards, and the window of latest rows a reader holds |

public protocol TranscriptRow: Sendable, Equatable {
    var id: String { get }
    var role: String { get }
    var content: String { get }
    var createdAt: String { get }
    var runId: String? { get }
    var source: String? { get }
    var metadata: ChatMessageMetadata? { get }
}

extension ChatMessageRecord: TranscriptRow {}

public struct TranscriptGroup<Row: TranscriptRow>: Identifiable, Sendable {
    public var id: String
    public var messages: [Row]
    public var isToolGroup: Bool
    public var gapAbove: Date?

    public init(id: String, messages: [Row], isToolGroup: Bool, gapAbove: Date? = nil) {
        (self.id, self.messages, self.isToolGroup, self.gapAbove) = (id, messages, isToolGroup, gapAbove)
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
            if row.metadata?.interactionMirror != nil {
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
        var previous: Date?
        for index in result.indices {
            let group = result[index]
            if let first = group.messages.first.flatMap({ UserDisplayFormatters.parseISOTimestamp($0.createdAt) }), let previous,
               first.timeIntervalSince(previous) > quietGap {
                result[index].gapAbove = first
            }
            previous = group.messages.last.flatMap { UserDisplayFormatters.parseISOTimestamp($0.createdAt) } ?? previous
        }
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
            hosts[reply.id, default: []] += groups[index].messages.filter { $0.metadata?.interactionMirror == nil }.map(\.id)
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
        func inRun(_ row: Row) -> Bool {
            (row.role == "system" && row.content.hasPrefix("[tool:")) || (row.role == "tool" && row.metadata?.interactionMirror == nil)
        }
        guard rows.indices.contains(index), inRun(rows[index]) else { return index }
        var start = index
        while start > 0, inRun(rows[start - 1]) { start -= 1 }
        return start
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
