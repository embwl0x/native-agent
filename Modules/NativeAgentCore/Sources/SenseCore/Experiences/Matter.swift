import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `Matter.swift` | Inbox matter projection and its available delivery routes; `shown` is the fingerprint of the request its words were made from |

public struct Matter: Sendable, Equatable {
    public enum Form: Sendable, Equatable {
        case words, ask, done, wentWrong

        var tone: PartFace.Tone {
            switch self {
            case .words: .plain
            case .ask: .attention
            case .done: .done
            case .wentWrong: .failed
            }
        }
    }

    public let id: String
    public let requested: Bool
    public let form: Form
    public let from: String
    public let title: String
    public let subtitle: String?
    public let summary: String
    public let words: String
    public let symbol: String?
    public let badge: String?
    public let open: String?
    public let choices: [PartFace.Action]
    public let evidence: [Experience.Ref]
    public let artifacts: [Experience.Ref]
    public let shown: String?

    public init(id: String, form: Form, from: String, title: String, subtitle: String? = nil, summary: String, words: String? = nil,
                symbol: String? = nil, badge: String? = nil, open: String? = nil, choices: [PartFace.Action] = [], evidence: [Experience.Ref] = [],
                artifacts: [Experience.Ref] = [], shown: String? = nil, requested: Bool = false) {
        self.requested = requested || form == .ask
        (self.id, self.form, self.from, self.title, self.subtitle, self.summary) = (id, form, from, title, subtitle, summary)
        (self.words, self.symbol, self.badge, self.open) = (words ?? summary, symbol, badge, open)
        (self.choices, self.evidence, self.artifacts, self.shown) = (choices, evidence, artifacts, shown)
    }

    public static let ownDecisions: Set<String> = ["body_decided", "harness_decided"]
    public static let approvals = "workflows/approvals/requests.json"
    public static let delegations = "delegations"
    public static let files = "file"
    public static let grants = "grant"
    public static let phones = "phone"
    public static let conversations = "chat/messages/"
    public static func messages(_ session: String) -> String { conversations + session }

    public func born(doors: [Door], steeredBy: [String] = ["unrecorded"]) -> Experience {
        var owes = Dictionary(uniqueKeysWithValues: doors.map { ($0.key, Experience.Obligation(to: $0.address)) })
        if form == .ask { owes["decide"] = .init(to: ForPerson.person) }
        return Experience(id: id, kind: form == .ask ? .decision : .message, evidence: evidence,
                          face: face(at: NativeTimestampFormat.fractionalZulu(Date())), addressedTo: [ForPerson.person], owes: owes, steeredBy: steeredBy)
    }

    func face(at: String, open first: String? = nil) -> Experience.Face {
        Experience.Face(words: words, artifacts: artifacts, row: PartFace.Row(id: id, title: title, detail: summary, value: badge, at: at,
                        symbol: symbol, tone: form.tone, open: first ?? open, actions: choices.isEmpty ? nil : choices),
                        from: from, subtitle: subtitle, shown: shown)
    }
}
