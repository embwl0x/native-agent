import BodyRuntime
import NativeAgentShared
// Blueprint: | `RowBeside.swift` | `RowBeside`: what a row stands among that is drawn with it (its step with only the titles and sends it looked up, its quiet word, the open words it said, whose words it answers, its Inbox rows and drawings, its trouble, the lines under it), and `ConversationStanding`: everything an answer about a conversation comes from, so two that are equal give the same answer |

struct RowBeside: Equatable, Sendable {
    final class Step: Equatable, Sendable {
        let message: ChatMessage
        let face: TranscriptRowFace
        let titles: [String: String?]
        let sends: [String: String?]

        init(_ message: ChatMessage, titles: [String: String], sends: [String: String]?) {
            self.message = message
            var named: [String: String?] = [:], sent: [String: String?] = [:]
            face = TranscriptRowFace.read(message, sendWord: { id in
                let word = Self.word(id, in: sends)
                sent[id] = .some(word)
                return word
            }) { handle in
                named[handle] = .some(titles[handle])
                return titles[handle]
            }
            self.titles = named
            self.sends = sent
        }

        static func == (lhs: Step, rhs: Step) -> Bool { lhs === rhs || lhs.face == rhs.face }

        func stands(_ message: ChatMessage, titles: [String: String], sends: [String: String]?) -> Bool {
            self.message == message && self.titles.allSatisfy { titles[$0.key] == $0.value }
                && self.sends.allSatisfy { Self.word($0.key, in: sends) == $0.value }
        }

        private static func word(_ id: String, in sends: [String: String]?) -> String? {
            guard let sends else { return "I can’t read the current status" }
            return sends[id]
        }
    }

    var step: Step?
    var checkedChanges: [TranscriptChange]?
    var line: String?
    var open: [OpenWords] = []
    var answers: InHand?
    var asked: [String: PartFace.Row] = [:]
    var issue: PartCallError?
    var drawings: [String: ViewDrawing] = [:]
    var trouble: TranscriptRowFace.Trouble?
    var under: [TranscriptQuietLine] = []
}

struct ConversationStanding: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        var apart: Int
        var rows: Range<Int>
    }

    var rows: [ChatMessage] = []
    var parts: [Part] = []
    var isThread = false
    var gap: TranscriptGap?
    var beside: [String: RowBeside] = [:]
}
