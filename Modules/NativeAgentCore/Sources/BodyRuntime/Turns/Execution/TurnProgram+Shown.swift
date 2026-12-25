import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TurnProgram+Shown.swift` | The turn log's record of what recall showed the model: the packet lines the program was given, matched against the opening really sent, and every delivery since; a resumed turn reads its own |

struct RecalledLine: Codable, Equatable, Sendable {
    let memory: RecalledMemory
    let line: String
}

extension TurnProgram {
    static let recalledReach = "context.recalled"

    var shown: ShownRecall? {
        var shown: ShownRecall?
        for row in log {
            guard let next = try? row.objectValue?["shown"]?.decoded(as: ShownRecall.self) else { continue }
            shown = shown?.adding(next) ?? next
        }
        return shown
    }

    func recalled(in opening: String) -> [RecalledMemory] {
        log.flatMap { row in
            (try? row.objectValue?["reach"]?.objectValue?[Self.recalledReach]?.decoded(as: [RecalledLine].self)) ?? []
        }.filter { opening.contains($0.line) }.map(\.memory)
    }
}
