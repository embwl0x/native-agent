import Foundation
import PersistenceCore
// Blueprint: | `MacVisionTextRedaction.swift` | `VisionTextRedaction`, `VisionRedactedText`: Recognized text goes through the one caption decision with its own boxes; what overlaps a secret goes with it |

public struct VisionRedactedText: Sendable, Equatable {
    public let raw: String
    public let json: JSONValue
    public var secret: Bool {
        if case .string = json { return false }
        return true
    }

    public init(raw: String, json: JSONValue) {
        self.raw = raw
        self.json = json
    }

    public var display: String? { secret ? nil : raw }
}

public enum VisionTextRedaction {
    public static func redact(boxes: [VisionTextBox], valueChars: Int = 120) -> [VisionRedactedText] {
        let shared = boxes.map { box in
            MacScreenViewTextRedaction.CaptionBox(
                frame: MacAXFrame(x: box.rect.x, y: box.rect.y, w: box.rect.w, h: box.rect.h), text: box.text)
        }
        var named = Array(repeating: MacScreenViewTextRedaction.CaptionKinds.none, count: boxes.count)
        for (caption, box) in shared.enumerated() {
            let kinds = MacScreenViewTextRedaction.CaptionKinds(caption: box.text)
            guard kinds.any else { continue }
            let others = shared.indices.filter { $0 != caption }
            for (index, names) in MacScreenViewTextRedaction.captionNames(kinds, at: box.frame, among: others.map { shared[$0] }) {
                named[others[index]] = names.merged(with: named[others[index]])
            }
        }
        var redacted = zip(boxes, named).map { box, caption in
            VisionRedactedText(raw: box.text, json: MacScreenViewTextRedaction.redactedLegendString(
                box.text, valueChars: valueChars, caption: caption))
        }
        var pending = redacted.indices.filter { redacted[$0].secret }
        while let secretIndex = pending.popLast() {
            for index in boxes.indices where !redacted[index].secret
                && boxes[index].rect.intersection(boxes[secretIndex].rect).area > 0 {
                redacted[index] = VisionRedactedText(
                    raw: boxes[index].text,
                    json: MacScreenViewTextRedaction.redactedText(boxes[index].text, reason: "overlapping_secret")
                )
                pending.append(index)
            }
        }
        return redacted
    }
}
