import Foundation
// Blueprint: | `HeldStretch.swift` | `HeldStretch`: rows of a conversation that stand together, and how many are missing before them; and the joints between several of them as the press is told them |

public struct HeldStretch: Codable, Equatable, Sendable {
    public var apart: Int
    public var rows: [HeldRow]

    public init(apart: Int, rows: [HeldRow]) { (self.apart, self.rows) = (apart, rows) }

    static func joints(_ stretches: [HeldStretch]) -> [String: TranscriptJoint] {
        var joints: [String: TranscriptJoint] = [:], start = 0, above: String?
        for stretch in stretches {
            if stretch.apart > 0, let first = stretch.rows.first(where: { $0.role != "system" || !$0.content.hasPrefix("[tool:") }) {
                joints[first.id] = TranscriptJoint(above: above, below: first.id, start: start, rows: stretch.apart,
                                                   day: UserDisplayFormatters.parseISOTimestamp(first.createdAt))
            }
            start += stretch.apart + stretch.rows.count
            above = stretch.rows.last?.id ?? above
        }
        return joints
    }
}
