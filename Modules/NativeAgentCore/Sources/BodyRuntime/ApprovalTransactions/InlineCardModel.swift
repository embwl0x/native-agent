import Foundation
import PersistenceCore
// Blueprint: | `InlineCardModel.swift` | Inline card state, choices and control values. |

public enum InlineCardKind: String, Sendable, Equatable, CaseIterable {
    case needsConnector
    case needsPermission
    case needsModelChoice
    case needsAPIKey
    case needsCapability
    case choose
}

/// Derive presentation from the lifecycle owner; never store a second lifecycle here.
public enum InlineCardState: String, Sendable, Equatable, CaseIterable {
    case pending
    case running
    case settled
    case declined
    case failed
    case stopped
    /// Terminal and honest about not knowing: neither done nor declined.
    case unknown
    /// Superseded asks retain a quiet receipt so only one identical ask stays live.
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
    /// Bound to the originating request, not to the last message: a second observation of the same blocked request updates this card.
    public let id: String
    public var sessionID = ""
    public var kind: InlineCardKind
    public var target: String
    public var title: String
    public var why: String
    public var primaryLabel: String
    public var secondaryLabel: String
    public var consequence: String
    public var state: InlineCardState
    public var persistenceNote: String?
    /// What the card collects, in order. Values never become transcript content.
    public var fields: [InlineCardField]
    /// An empty form may sign in; entering a value switches the primary to saving it.
    public var signInLabel: String?
    public var fullSetupLabel: String?
    public var choices: [InlineCardChoice]
    public var scopeLines: [String]
    public var busyNote: String?
    public var restartNote: String?
    /// An open permission card's macOS grants as the app reads them now: what took and what is left. Filled where cards are read
    /// (`InlineInteractionCoordinator.grantsNow`), never stored.
    public var grantsNow: String?
    public var outcome: String?
    public var outcomeMeta: String?
    public var canRetry: Bool

    public var needsAttention: Bool {
        !state.isTerminal || ([.failed, .stopped].contains(state) && canRetry)
    }

    public init(
        id: String,
        kind: InlineCardKind,
        target: String = "",
        title: String,
        why: String,
        primaryLabel: String,
        secondaryLabel: String = "Not now",
        consequence: String,
        state: InlineCardState = .pending,
        persistenceNote: String? = nil,
        fields: [InlineCardField] = [],
        signInLabel: String? = nil,
        fullSetupLabel: String? = nil,
        choices: [InlineCardChoice] = [],
        scopeLines: [String] = [],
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
        self.consequence = consequence
        self.state = state
        self.persistenceNote = persistenceNote
        self.fields = fields
        self.signInLabel = signInLabel
        self.fullSetupLabel = fullSetupLabel
        self.choices = choices
        self.scopeLines = scopeLines
        self.busyNote = busyNote
        self.restartNote = restartNote
        self.outcome = outcome
        self.outcomeMeta = outcomeMeta
        self.canRetry = canRetry
    }

}
