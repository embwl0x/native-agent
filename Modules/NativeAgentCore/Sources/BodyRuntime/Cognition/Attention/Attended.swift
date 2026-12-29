import Foundation
import SenseCore
import MindCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `Attended.swift` | The admitted members and their contributions to a thought or work hour |

public struct Attended: Sendable {
    let claim: AttentionClaim?
    public var node: AttentionNode? { claim?.node }
    public var drive: Double? { claim?.drive }
    public let happenings: [Experience]
    public let earlierDrive: Attention.EarlierDrive?
    public let readings: JSONValue?

    struct Judgment: Sendable {
        let worth: Double
        let door: String?
        let crossed: JSONValue?
        let answers: JSONValue?
        let heard: String?
        let silent: Bool
        let current: Bool
        let mark: JSONValue?
        let cites: String?

        func add(to fields: inout [String: JSONValue]) {
            fields["worth"] = .double(worth)
            fields["mark"] = mark
            fields["cites"] = cites.map(JSONValue.string)
        }
    }

    static func judgments(_ rows: [ExperienceStore.Detail], members: [Experience], epoch: UInt64) throws -> [String: Judgment] {
        let byID = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: Judgment] = [:]
        for detail in rows {
            let row = try JSONValue.parse(detail.row).objectValue
            guard let worth = row?["worth"]?.numberValue(coercingStrings: false, finiteOnly: true), worth >= 0 else {
                throw Attention.RecordError.malformedDetail(detail.seq, "Invalid landed worth")
            }
            let door = row?["door"]?.stringValue
            if worth > 0, door?.isEmpty != false {
                throw Attention.RecordError.malformedDetail(detail.seq, "A landing with positive worth requires the door it came through")
            }
            let said = row?["said"]?.objectValue
            let touch = row?["felt"]?.objectValue?["touch"]?.objectValue
            let crossed = said?["crossed"] == .bool(true)
            let current = (row?["epoch"] ?? .string("0")) == .string(String(epoch))
            var cited: String?
            if current, let id = said?["cites"]?.stringValue, result[id]?.current == true,
               let prior = byID[id], let member = byID[detail.subject], Attention.sameSubject(prior, member) {
                cited = id
            }
            result[detail.subject] = Judgment(worth: worth, door: door,
                crossed: crossed ? touch?["crossed"] : nil,
                answers: !crossed && said?["answers"] == .bool(true) ? touch?["answers"] : nil,
                heard: touch?["heard"]?.stringValue, silent: worth == 0 && !crossed, current: current,
                mark: current ? said?["mark"] : nil, cites: cited)
        }
        return result
    }

    let judgments: [String: Judgment]
    public let mode: String
    public let unread: String?
    public let night: JSONValue?

    init(claim: AttentionClaim? = nil, happenings: [Experience], readings: JSONValue?, mode: String, unread: String? = nil,
         night: JSONValue? = nil, earlierDrive: Attention.EarlierDrive? = nil, judgments: [String: Judgment] = [:]) {
        self.claim = claim; self.happenings = happenings; self.readings = readings; self.mode = mode; self.unread = unread
        self.night = night; self.earlierDrive = earlierDrive
        self.judgments = judgments
    }

    func contributingDoors(_ ids: [String]) -> Set<String> {
        Set(ids.compactMap { id -> String? in
            guard let judgment = judgments[id], judgment.worth > 0 else { return nil }
            return judgment.door
        })
    }

    public var happeningIDs: [String] { includingEarlierDrive(happenings.map(\.id)) }

    func includingEarlierDrive(_ current: [String]) -> [String] {
        guard let earlierDrive else { return current }
        var ids = current
        var known = Set(current)
        for id in earlierDrive.happenings where known.insert(id).inserted { ids.append(id) }
        return ids
    }
}
