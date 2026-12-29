import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryLimit.swift` | The user's own reason for a concession, what it cost and the last local day it applies, kept and worded with the agreement |

enum MemoryLimit: Codable, Sendable, Equatable {
    case plain
    case only(under: String, instead: String?, through: String?)
    case invalid

    static let key = "preference_limit"

    init?(_ object: [String: Any]) {
        func supplied(_ key: String) -> Bool { object[key] != nil && !(object[key] is NSNull) }
        guard supplied("under") || supplied("instead") || supplied("through") else {
            guard object["under"] is NSNull else { return nil }
            self = .plain
            return
        }
        guard let reason = object["under"] as? String,
              !supplied("instead") || object["instead"] is String,
              !supplied("through") || object["through"] is String else {
            self = .invalid
            return
        }
        self = .only(under: reason, instead: object["instead"] as? String, through: object["through"] as? String)
    }

    func stamp(_ fields: inout [String: JSONValue], words: String, at: Date) -> Bool {
        switch self {
        case .invalid: return false
        case .plain:
            fields[Self.key] = .null
        case .only(let reason, let instead, let through):
            let direct = MemoryManagerLane.unquotedHumanMessage(words)
            func quoted(_ span: String) -> Bool {
                span.trimmedNonEmpty != nil && span.count <= 60 && span.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
                    && words.contains(span) && direct.contains(span) && !ContextSecretContentPolicy.containsSecretLikeContent(span)
            }
            guard quoted(reason), instead.map(quoted) ?? true else { return false }
            var limit: [String: JSONValue] = ["under": .string(reason)]
            limit["instead"] = instead.map(JSONValue.string)
            if let through {
                guard let due = MemoryDueDateStamp.due(through), due.allDay, due.dayEnds > at,
                      NativeTimestampFormat.calendarDay(due.at) == through else { return false }
                limit["through"] = .string(through)
                fields["valid_to"] = .string(NativeTimestampFormat.plainZulu(due.dayEnds))
            }
            fields[Self.key] = .object(limit)
        }
        return true
    }

    static func carry(from held: [String: JSONValue], into fields: inout [String: JSONValue]) {
        let incoming = fields[key]
        guard let prior = held[key]?.objectValue, var current = (incoming ?? .object(prior)).objectValue,
              current["under"] == prior["under"] else { return }
        if current["instead"] == nil { current["instead"] = prior["instead"] }
        if incoming?.objectValue?["through"] == nil, let day = prior["through"] {
            current["through"] = day
            fields["valid_to"] = held["valid_to"]
        }
        fields[key] = .object(current)
    }

    static func wording(_ text: String, metadata: JSONValue?) -> String {
        wording(text, limit: metadata?.objectValue?[key])
    }

    static func wording(_ text: String, limit: JSONValue?) -> String {
        guard let limit = limit?.objectValue,
              let reason = limit["under"]?.nonblankString else { return text }
        let day = limit["through"]?.nonblankString.map { ", through " + $0 } ?? ""
        let cost = limit["instead"]?.nonblankString.map { ", gave up “" + $0 + "”" } ?? ""
        return "Only because “\(reason)”\(day)\(cost) — \(text)"
    }
}

extension MemoryRecord {
    package var wording: String { MemoryLimit.wording(text, metadata: extras) }
    package func wording(of passage: String) -> String { MemoryLimit.wording(passage, metadata: extras) }
    package var limitDay: String? { extras?.objectValue?[MemoryLimit.key]?.objectValue?["through"]?.nonblankString }
}

extension ProposalRecord {
    package var wording: String { MemoryLimit.wording(content, metadata: metadata) }
}

extension StoredProposal {
    package var wording: String { MemoryLimit.wording(content, metadata: metadata) }
}

extension StoredMemory {
    package var wording: String { MemoryLimit.wording(content, metadata: metadata) }
}
