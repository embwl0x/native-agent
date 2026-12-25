import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `InlineCardModel.swift` | Inline card state, choices and control values, and its words: one paragraph for what a yes does and takes, a line for each sense macOS gates (rows of their own where the card is drawn), one for how long it lasts and what not now means |

public enum InlineCardKind: String, Sendable, Equatable, CaseIterable {
    case needsConnector
    case needsPermission
    case needsModelChoice
    case needsAPIKey
    case needsCapability
    case choose
}

public enum InlineCardState: String, Sendable, Equatable, CaseIterable {
    case pending
    case running
    case settled
    case declined
    case failed
    case stopped
    case unknown
    case superseded

    public var isTerminal: Bool {
        switch self {
        case .pending, .running: return false
        case .settled, .declined, .failed, .stopped, .unknown, .superseded: return true
        }
    }
}

public struct InlineCardChoice: Identifiable, Sendable, Equatable {
    public let id: String
    public var title: String
    public var note: String?

    public init(id: String, title: String, note: String? = nil) {
        self.id = id
        self.title = title
        self.note = note
    }
}

public struct InlineCardModel: Identifiable, Sendable, Equatable {
    public let id: String
    public var sessionID = ""
    public var kind: InlineCardKind
    public var target: String
    public var title: String
    public var why: String
    public var primaryLabel: String
    public var secondaryLabel: String
    public var state: InlineCardState
    public var fields: [InlineCardField]
    public var signInLabel: String?
    public var fullSetupLabel: String?
    public var choices: [InlineCardChoice]
    public var takes: [String]
    public var lasts: String?
    public var busyNote: String?
    public var restartNote: String?
    public var senses: [PartFace.Row] = []
    public var phone = false
    public var outcome: String?
    public var outcomeMeta: String?
    public var canRetry: Bool

    public var needsAttention: Bool {
        !state.isTerminal || ([.failed, .stopped].contains(state) && canRetry)
    }

    public var words: String { said([sensed]) }

    public var lead: String { said([]) }

    public var sensed: String {
        let dark = senses.filter { $0.tone == .quiet }.map(Self.line), told = senses.filter { $0.tone != .quiet }.map(Self.line)
        return (told + (dark.isEmpty ? [] : ["Not on yet:"] + dark.map { "- " + $0 })).joined(separator: "\n")
    }

    private static func line(_ sense: PartFace.Row) -> String { sense.title + ": " + (sense.detail ?? "") }

    private func said(_ rows: [String]) -> String {
        let steps: [String?] = needsAttention ? takes : []
        let says: [String?] = switch state {
        case .pending: [why] + steps
        case .running: [why] + (senses.isEmpty ? steps : [])
        case .unknown where lasts != nil: [why, outcomeMeta]
        default: [outcome, outcomeMeta] + steps
        }
        guard needsAttention else { return SentenceEnd.joined(says) }
        let options = choices.compactMap { choice in choice.note.map { choice.title + ": " + $0 } }
        return ([SentenceEnd.joined(says)] + rows + [state == .running ? busyNote ?? "" : ""] + options + [lasts ?? ""])
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public init(
        id: String,
        kind: InlineCardKind,
        target: String = "",
        title: String,
        why: String,
        primaryLabel: String,
        secondaryLabel: String = "Not now",
        state: InlineCardState = .pending,
        fields: [InlineCardField] = [],
        signInLabel: String? = nil,
        fullSetupLabel: String? = nil,
        choices: [InlineCardChoice] = [],
        takes: [String] = [],
        lasts: String? = nil,
        busyNote: String? = nil,
        restartNote: String? = nil,
        outcome: String? = nil,
        outcomeMeta: String? = nil,
        canRetry: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.target = target
        self.title = title
        self.why = why
        self.primaryLabel = primaryLabel
        self.secondaryLabel = secondaryLabel
        self.state = state
        self.fields = fields
        self.signInLabel = signInLabel
        self.fullSetupLabel = fullSetupLabel
        self.choices = choices
        self.takes = takes
        self.lasts = lasts
        self.busyNote = busyNote
        self.restartNote = restartNote
        self.outcome = outcome
        self.outcomeMeta = outcomeMeta
        self.canRetry = canRetry
    }

}
