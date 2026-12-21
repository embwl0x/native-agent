import Foundation
import Observation
// Blueprint: | `PhoneNoticeCauses.swift` | A notice in the user's words beside the developer cause it was translated from, for the callers that record one; the last twenty, held in memory and read in Diagnostics |

@MainActor
@Observable
final class PhoneNoticeCauses {
    struct Entry: Identifiable {
        let id = UUID()
        let at: Date
        let notice: String
        let cause: String
    }

    static let shared = PhoneNoticeCauses()
    static let limit = 20
    private(set) var entries: [Entry] = []

    @discardableResult
    func noted(_ notice: String, cause: String) -> String {
        NSLog("[NativeAgentMobile] %@ Cause: %@", notice, cause)
        let entry = Entry(at: Date(), notice: notice, cause: cause)
        if let first = entries.first, first.notice == notice, first.cause == cause {
            entries[0] = entry
        } else {
            entries.insert(entry, at: 0)
            if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        }
        return notice
    }
}
