import Foundation
import NativeAgentShared
// Blueprint: | `MakeStudio+Measure.swift` | What a made version is, read once from its own file: its type, its size, a video's length, and the title written in it |

extension MakeStudio {
    public struct Measure: Sendable, Equatable {
        public var type: String
        public var title: String?
        public var width: Double?
        public var height: Double?
        public var seconds: Double?
    }

    @concurrent static func measure(_ file: URL) async -> Measure {
        let type = fileType(file)
        var measure = Measure(type: type, title: ownTitle(file, type: type))
        if let shape = await Sight.shape(of: file, type: type, takes: takes(of: file)) { (measure.width, measure.height, measure.seconds) = (shape.width, shape.height, shape.seconds) }
        return measure
    }

    static func ownTitle(_ file: URL, type: String) -> String? {
        if webTypes.contains(type) { return openingWords(of: file).flatMap { title(in: $0) } }
        if type == BoardDocument.viewType {
            return openingWords(of: file).flatMap { try? BoardDocument($0) }?.view?["title"]?.stringValue
        }
        if type == Reel.type { return openingWords(of: file).flatMap { try? Reel($0) }?.title }
        return ["md", "markdown"].contains(type) ? openingWords(of: file).flatMap { heading(in: $0) } : nil
    }

    private static func openingWords(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: MakePreviewFace.wordsLimit)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func title(in html: String) -> String? {
        guard let open = html.range(of: "<title>", options: .caseInsensitive),
              let close = html.range(of: "</title>", options: .caseInsensitive, range: open.upperBound..<html.endIndex) else { return nil }
        var title = html[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        for (written, meant) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            title = title.replacingOccurrences(of: written, with: meant)
        }
        return title.isEmpty ? nil : title
    }

    private static func heading(in text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }
        guard let line, line.hasPrefix("# ") else { return nil }
        let title = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }
}
