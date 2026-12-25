import Foundation
import NativeAgentCore
// Blueprint: | `ServedAsks.swift` | `ServedAsks`: one audience's asks in one vector space, and which memories each of them stood on or passed over; a new ask is near one when their likeness stands out past the best that chance gives among them, or when it is the same ask again, and only memories with no retained use carry a past reading to a near ask |

package struct ServedAsks: Sendable {
    package struct Key: Hashable, Sendable {
        package let audience: String
        package let epoch: String

        package init(audience: String, epoch: String) {
            self.audience = audience
            self.epoch = epoch
        }
    }

    package struct Near: Equatable, Sendable {
        package var ahead: [String: Double] = [:]
        package var passed: [String: Double] = [:]

        package init() {}
    }

    struct Mark: Sendable {
        let memory: String
        let heard: String
        let at: String
        let used: Bool
        let reading: String?
        let strength: Double?
    }

    private let asks: [Int: VectorMatrix<String>]
    private let marks: [String: [Mark]]
    private let worn: [String: Double]
    private static let wornPasses = 3

    init(_ asks: [(heard: String, vector: [Float])], marks: [Mark]) {
        self.asks = VectorMatrix.grouped(asks.compactMap { ask in VectorReading(ask.vector).map { (ask.heard, $0) } }, centering: false)
        let lastUse = Dictionary(marks.filter(\.used).map { ($0.memory, $0.at) }, uniquingKeysWith: max)
        let unused = marks.compactMap { mark -> (reading: String, strength: Double)? in
            guard !mark.used, let reading = mark.reading, let strength = mark.strength, strength.isFinite,
                  lastUse[mark.memory].map({ $0 < mark.at }) ?? true else { return nil }
            return (reading, strength)
        }
        worn = Dictionary(grouping: unused) { $0.reading }.filter { $0.value.count >= Self.wornPasses }
            .compactMapValues { marks in marks.map { $0.strength }.max() }
        self.marks = Dictionary(grouping: marks.filter { $0.used || ($0.reading != nil && lastUse[$0.memory] == nil) }, by: \.heard)
    }

    package func near(_ ask: [Float], besides heard: String, sameAsk mark: Double) -> Near {
        var near = Near()
        near.passed = worn
        guard !marks.isEmpty, let reading = VectorReading(ask), let matrix = asks[reading.width],
              let column = matrix.score([reading]).cosines.first else { return near }
        let others = zip(matrix.ids, column).filter { $0.0 != heard }
        let crowd = VectorMath.isCrowd(others.count) ? VectorMath.Crowd(others.map(\.1)) : nil
        let bar = VectorMath.bestOfChance(among: others.count)
        for (id, cosine) in others {
            let same = cosine >= mark
            guard let memories = marks[id] else { continue }
            let past = (crowd?.standout(cosine, inPlaceOf: cosine) ?? 0) - bar
            guard same || crowd != nil && past >= 0 else { continue }
            let ahead = past.isFinite ? max(0, past) : 0
            for memory in memories {
                if memory.used {
                    near.ahead[memory.memory] = max(near.ahead[memory.memory] ?? 0, ahead)
                } else if let reading = memory.reading, let strength = memory.strength, strength.isFinite {
                    near.passed[reading] = max(near.passed[reading] ?? strength, strength)
                }
            }
        }
        return near
    }
}
