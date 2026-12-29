import Foundation
import NativeAgentShared
// Blueprint: | `AgentMessageStanding.swift` | What is known of one message sent to a contact: whether it left, whether the contact acknowledged it and whether an answer can still come, and the one wording of it every face shows |

public struct AgentMessageStanding: Equatable, Sendable {
    public enum Departure: Equatable, Sendable { case queued, going, left, held, unclaimed, approval, stayed, unread, unknown }
    public enum Answer: Equatable, Sendable { case came, awaited, none, unasked, refused, ended, stopped, unknown }

    public var departure: Departure
    public var heard: Bool
    public var answer: Answer
    public var contact: String
    public var why: String?
    var arrivedAt: Date?
    var answering = false
    var observation: String?

    public var awaited: Bool { answer == .awaited && (departure == .left || departure == .going) }

    static let pending = "Not sent yet"

    public var word: String {
        if let observation { return observation }
        if answer == .came { return "Answered" }
        if answering && answer == .awaited { return "Being answered" }
        switch departure {
        case .going: return "Sending…"
        case .queued, .held, .approval: return Self.pending
        case .stayed: return "Not sent"
        case .unread, .unknown: return "I can’t tell whether this was sent"
        case .unclaimed: return "Not picked up"
        case .left: break
        }
        let reached = heard ? "Heard" : "Sent"
        switch answer {
        case .came, .none, .unasked: return reached
        case .awaited: return reached + " · waiting for the answer"
        case .refused: return reached + " · turned down"
        case .ended: return reached + " · I haven’t seen an answer"
        case .stopped: return reached + " · I stopped waiting"
        case .unknown: return reached + " · I can’t tell whether it was answered"
        }
    }

    var datedWord: String {
        guard let arrivedAt else { return word }
        let at = NativeTimestampFormat.local(arrivedAt)
        return word == "Arrived" ? word + " " + at : word + " · arrived " + at
    }

    public var detail: String? {
        let arrival = arrivedAt.map { "Arrived " + NativeTimestampFormat.local($0) + "." }
        if answer == .came || observation != nil { return arrival }
        let said: String?
        switch departure {
        case .queued: said = why == nil ? "It goes once \(contact) answers the message before it." : nil
        case .unread: said = "I couldn’t read my record of what I sent \(contact)."
        case .going: said = "It’s on its way to \(contact)."
        case .held: said = "I’m keeping it here until \(contact) checks in, then it goes."
        case .unclaimed: said = "The session of \(contact) it was for ended before calling in for it. It goes to the next one that takes that name."
        case .approval: said = "It goes to \(contact) once you approve it."
        case .stayed: said = why == nil ? "Nothing reached \(contact)." : nil
        case .unknown: said = "I haven’t seen a receipt or an answer from \(contact). Either would confirm it arrived. I won’t send it again by myself."
        case .left:
            switch answer {
            case .came: said = nil
            case .none: said = (heard ? "\(contact) has it and hasn’t answered." : "\(contact) hasn’t said it arrived.")
                + " An answer can still come here."
            case .unasked: said = heard ? "\(contact) has it. No answer was asked for." : "No answer was asked for."
            case .awaited: said = heard ? "\(contact) has it. The answer lands here." : "The answer lands here."
            case .refused: said = why == nil ? "\(contact) turned it down." : nil
            case .ended: said = why == nil ? "I haven’t seen an answer from \(contact)." : nil
            case .stopped: said = "If \(contact) answers, it still lands here."
            case .unknown: said = "It left, and I lost sight of the answer. If one comes, it lands here. I won’t send it again by myself."
            }
        }
        let parts = [arrival, said, why].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    public var shown: ContactMessageStanding { ContactMessageStanding(word: word, detail: detail) }
}
