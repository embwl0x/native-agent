import Foundation
import Synchronization

// Blueprint: | `MacDocumentReadTakeover.swift` | `MacDocumentReadTakeover.mark`: Physical takeover blocks later read-scroll emissions |

final class MacDocumentReadTakeover: Sendable {
    private let takenOver = Atomic(false)
    func mark() { takenOver.store(true, ordering: .releasing) }
    var occurred: Bool { takenOver.load(ordering: .acquiring) }
}
