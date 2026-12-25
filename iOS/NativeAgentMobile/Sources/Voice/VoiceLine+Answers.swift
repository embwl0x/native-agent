import Foundation
import NativeAgentShared
// Blueprint: | `VoiceLine+Answers.swift` | One spoken question from local save through verified pickup or join, the answer's last playable phrase and the outcome kept while the line is open |

extension VoiceLine {
    struct Question: Equatable {
        static let unsent = "I couldn’t send that."
        let id: String
        var place: ReadingPlace
        var reader: String
        var after: SpokenPosition?
        let aloud: Bool
        var sounded = false
        var progress = Progress.saving

        enum Progress: Equatable {
            case saving, saved, waiting, taken, growing, final, silent
            case ended(Outcome, pending: Bool)
        }

        enum Outcome: Equatable {
            case released, written, waiting, failed, stopped, changed, unmatched, unreadable, unsent

            var words: String? {
                switch self {
                case .released: nil
                case .written: "That’s in Chat."
                case .waiting: "I’m waiting. Check Chat."
                case .failed: "I couldn’t finish that."
                case .stopped: "I stopped before finishing."
                case .changed: "My answer changed. It’s in Chat."
                case .unmatched: "I couldn’t tell where the new answer starts."
                case .unreadable: "I couldn’t read the answer on this iPhone."
                case .unsent: Question.unsent
                }
            }
        }

        var ended: Bool {
            switch progress {
            case .final, .silent, .ended: true
            default: false
            }
        }
    }

    func stopAnswer(for run: String? = nil, cutIn: Bool = false) {
        if let run, run != question?.reader && run != question?.id { return }
        clearAnswer(cutIn: cutIn)
        settleAnswers()
    }

    func clearAnswer(cutIn: Bool = false) {
        speaker.dismiss()
        playback.end(cutIn: cutIn)
        question = nil
    }

    func receive(in session: String, live: ConversationRoom, spoken: ConversationRoom?, previous: ConversationRoom) {
        guard var current = question, !current.ended, current.place.pairing == ChatStore.shared.currentPairing else { return }
        if current.place.session == ChatStore.nilQueueSessionKey { current.place = ReadingPlace(pairing: current.place.pairing, session: session) }
        guard current.place.session == session else { return }
        func asked(_ run: String) -> ConversationRoom.Asked? { live.asked[run] ?? spoken?.asked[run] }
        let original = asked(current.id)
        let joined = original?.isUntaken == false ? original?.joined : nil
        let changedReader = joined != nil && current.reader == current.id
        if let joined {
            guard !joined.isEmpty, joined != current.id, let after = original?.joinedAfter, after.count >= 0,
                  changedReader || current.reader == joined && current.after == after else { return finishAnswer(.unmatched) }
            current.reader = joined
            current.after = after
        }
        let run = current.reader
        let request = asked(run)
        let received = joined != nil || (original?.isOpen == true && original?.isUntaken == false && original?.taken != nil)
        let pickup = received && (current.progress == .saved || current.progress == .waiting)
        if pickup {
            current.progress = .taken
            TalkTimings.shared.mark(current.id, \.received)
        } else if original?.isUntaken == true, current.progress == .saved {
            current.progress = .waiting
        }
        if current != question { question = current }
        if let ending = request?.ending, request?.isUntaken == false {
            switch ending.state {
            case "silent":
                question?.progress = .silent
                playback.finishGrowing(run: run)
                speaker.dismiss()
                settleAnswers()
            case "cancelled": finishAnswer(.stopped)
            default: finishAnswer(.failed)
            }
            return
        }
        if let answer = live.answer(to: run) ?? spoken?.answer(to: run) {
            if answer.terminalState == "waiting" { return finishAnswer(.waiting) }
            guard answer.completionState == "completed" else {
                return finishAnswer(answer.completionState == "failed" ? .failed : .stopped)
            }
            return read(answer, for: current)
        }
        if spoken?.readError != nil { return finishAnswer(.unreadable) }
        if let message = live.messages.last(where: { $0.isStreaming && $0.runId == run })
            ?? spoken?.messages.last(where: { $0.isStreaming && $0.runId == run }), !message.text.isEmpty {
            let prior = previous.messages.last { $0.id == message.id }
            if changedReader || prior?.text != message.text || prior?.kept != message.kept {
                read(message, for: current)
            }
        }
        if pickup, question?.progress == .taken { signalHandoff() }
    }

    private func read(_ message: ChatMessage, for current: Question) {
        guard current.aloud, speaksAnswers else {
            if !message.isStreaming { finishAnswer(.written) }
            else if current.progress != .growing { question?.progress = .growing }
            return
        }
        TalkTimings.shared.reply(current.id, text: message.text, after: current.after)
        if !message.isStreaming {
            speaker.dismiss()
            question?.progress = .final
        }
        guard playback.receive(run: current.reader, text: message.text, kept: message.kept, finished: !message.isStreaming,
                               after: current.after, whole: message.isWhole) else {
            return finishAnswer(current.after != nil && !current.sounded ? .unmatched : .changed)
        }
        settleAnswers()
    }

    func finishAnswer(_ outcome: Question.Outcome) {
        guard question != nil else { return }
        question?.progress = .ended(outcome, pending: phase == .open && ready)
        speaker.dismiss()
        if playback.isGrowing || !playback.isIdle {
            let held = playback.isHeld
            playback.end()
            if held { playback.hold() }
        }
        if let words = outcome.words, outcome != .written && outcome != .unsent { notice = Notice(words: words) }
        TalkTimings.shared.settle()
        settleAnswers()
    }

    func settleAnswers() {
        guard playback.isIdle else { return }
        if let question {
            switch question.progress {
            case .final: return finishAnswer(question.sounded ? .released : .written)
            case .silent: return finishAnswer(.released)
            case .ended: break
            default: if question.aloud && speaksAnswers && !backgroundIsSpent && !standing.needsUser { return }
            }
        }
        guard phase == .answering, take == nil, finishing.isEmpty, carried == 0 else { return }
        closeLine()
    }
}
