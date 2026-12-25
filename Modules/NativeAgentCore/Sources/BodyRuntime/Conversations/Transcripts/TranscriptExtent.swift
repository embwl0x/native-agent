// Blueprint: | `TranscriptExtent.swift` | `TranscriptExtent`: how many of a conversation's newest messages a page shows, reaching back to the ones it was already showing |

public enum TranscriptReach: Sendable {
    case latest(Int)
    case through(message: String, before: Int)
}

struct TranscriptExtent: Sendable {
    var rows: Int
    var anchors: [String: Int] = [:]

    mutating func locate(in messages: [HistoryChatMessage], newer: Int = 0) {
        guard !anchors.isEmpty else { return }
        for index in messages.indices.reversed() {
            guard let id = messages[index].savedMessageID,
                  let preceding = anchors.removeValue(forKey: id) else { continue }
            let distance = newer + (messages.count - index)
            rows = max(rows, distance + min(preceding, Int.max - distance))
            if anchors.isEmpty { return }
        }
    }

    func covered(by count: Int) -> Bool { count >= rows && anchors.isEmpty }
}
