import Foundation
// Blueprint: | `ZoneThing+Light.swift` | A message as a phone keeps it: without a step's input and its result's words, still provable by the seal the Mac put on the whole |

extension ZoneThing {
    private static let toolWords = ["input", "inputJSON", "result_summary", "resultSummary", "before_content", "after_content"]

    public var light: ZoneThing {
        guard kind == .message, let lighter = Self.withoutToolWords(body) else { return self }
        var copy = self
        copy.sealedBody = sealedBody ?? SHA256Hex.of(utf8: body)
        copy.body = lighter
        return copy
    }

    private static func withoutToolWords(_ body: String) -> String? {
        guard toolWords.contains(where: { body.contains("\"\($0)\"") }),
              var message = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              var row = message["row"] as? [String: Any], var metadata = row["metadata"] as? [String: Any] else { return nil }
        for key in toolWords { metadata[key] = nil }
        row["metadata"] = metadata
        message["row"] = row
        guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

extension ZoneRead {
    public var light: ZoneRead {
        var copy = self
        copy.changed = changed.map(\.light)
        return copy
    }
}
