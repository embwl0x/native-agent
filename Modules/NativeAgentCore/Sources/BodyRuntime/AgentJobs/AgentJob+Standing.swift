import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `AgentJob+Standing.swift` | How a commission stands, in one set of words: its short label, how it ended and what about it is not certain, said the same in the agent's reading, the return and the Desk |

extension AgentJob {
    struct Checking: Codable, Sendable, Equatable {
        let what: String
        let startedAt: Date
    }

    var isChecking: Bool { state == .working && checking != nil }
    var isContinuing: Bool { state == .needsYou && request?.resumes.map { ChatCancelFlag.inFlightRunIDs().contains($0) } == true }
    var endingUnknown: Bool { state.isTerminal && attempt.map { $0.sent != nil && $0.ending == nil } == true }
    var stopPending: Bool { !state.isTerminal && attempt?.stop != nil && ending == nil }

    var label: String {
        switch state {
        case .working where checking != nil: "Checking its work"
        case .working: stopPending ? "Stop asked, not confirmed" : following ?? codexWait?.label ?? (isOwn || messageStanding == nil ? "Working" : messageWord)
        case .needsYou where isContinuing: stopPending ? "Stop asked, not confirmed" : "Working on from the user's answer"
        case .needsYou:
            switch asks {
            case .agent: "Waiting for the agent's answer"
            case .elsewhere: "Waiting for an answer in " + name
            case .user, nil: "Waiting for the user's answer"
            }
        case .stopped where endingUnknown && !isOwn: "No longer watched"
        case .failed where endingUnknown: "No confirmed result"
        case .done: "Done, its check passed"
        case .delivered where attempt?.relay?.reported != nil && judgment == nil: "Reported, unverified"
        case .delivered: checkGap.map { "Delivered, " + $0 } ?? (send == nil ? "Delivered" : "Answered")
        case .failed: failedCheck ?? "Failed"
        case .stopped: stopStands && attempt?.stopBy == .user ? "Stopped by the user" : "Stopped"
        }
    }

    private var checkGap: String? {
        switch check?.verdict {
        case .unchanged?: "the file its check names was not changed"
        case .unfinished?: "the check did not finish"
        case .cutOff?: "the check was cut off"
        case .passed?, .failed?, .unavailable?: nil
        case nil: done != nil ? "no check result recorded" : send != nil ? report == nil ? "no final answer recorded" : nil : "no check was set"
        }
    }

    private var failedCheck: String? {
        switch check?.verdict {
        case .failed?: "Its check did not pass"
        case .unavailable?: "Its check could not run"
        default: nil
        }
    }

    var ended: String {
        let last = label + "."
        guard endingUnknown, let why = attempt?.sight?.why else { return last }
        return last + " " + why.words.prefix(1).uppercased() + why.words.dropFirst() + "."
    }

    var uncertain: [String] {
        var words: [String] = []
        if endingUnknown {
            let sight = attempt?.sight
            if send != nil, messageStanding?.heard == true { words.append("Its message was found in \(name)’s session.") }
            words.append("Why its ending is unknown: " + (sight?.why.words ?? "not recorded") + ". "
                + (sight?.seen.map { "Last seen \(NativeTimestampFormat.local($0))." }
                    ?? (sight?.why == .unmatched ? "I haven’t seen a matching turn there." : "When it was last seen was not recorded.")))
        }
        if stopPending {
            words.append("It was asked to stop and has not confirmed." + (attempt?.stopSent.map {
                " The stop was sent \(NativeTimestampFormat.local($0)). " + (attempt?.stopAnswer ?? "No answer to it was recorded.") } ?? ""))
        }
        if state.isTerminal, report?.partial == true { words.append("Its text is what it had given before it ended, not a finished answer.") }
        if let report, report.truncated, report.whole == nil { words.append("Only part of its text was kept.") }
        if state.isTerminal, let gap = checkGap, done != nil { words.append(gap.prefix(1).uppercased() + gap.dropFirst() + ": its work is neither passed nor failed.") }
        if let unclosed = attempt?.unclosed { words.append("Its program did not confirm that it closed: " + unclosed) }
        if let gap = left?.gap { words.append("The files it left may not all be listed: " + gap) }
        return words
    }
}
