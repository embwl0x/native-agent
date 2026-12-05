import Foundation
import SenseCore
import MindCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `Attended.swift` | Carry the evidence admitted into a thought |

public struct Attended: Sendable {
    public let node: AttentionNode?
    public let drive: Double?
    public let happenings: [Experience]
    public let earlierDrive: Attention.EarlierDrive?
    public let readings: JSONValue?
    public let crossedByHappening: [String: JSONValue]
    public let mode: String
    /// A reading that failed while the thought was gathered, said in the thought rather than hidden.
    public let unread: String?
    public let night: JSONValue?
    let hour: (happening: String, opportunity: HourOpportunity)?

    public init(node: AttentionNode?, drive: Double?, happenings: [Experience], readings: JSONValue?, mode: String, unread: String? = nil,
                night: JSONValue? = nil, earlierDrive: Attention.EarlierDrive? = nil, crossedByHappening: [String: JSONValue] = [:],
                hour: (happening: String, opportunity: HourOpportunity)? = nil) {
        self.node = node; self.drive = drive; self.happenings = happenings; self.readings = readings; self.mode = mode; self.unread = unread
        self.night = night; self.earlierDrive = earlierDrive
        self.crossedByHappening = crossedByHappening
        self.hour = hour
    }

    public var happeningIDs: [String] {
        var ids = happenings.map(\.id)
        for id in earlierDrive?.happenings ?? [] where !ids.contains(id) { ids.append(id) }
        return ids
    }
}
