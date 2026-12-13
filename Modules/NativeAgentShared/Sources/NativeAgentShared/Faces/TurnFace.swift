import Foundation
import SwiftUI
// Blueprint: | `TurnFace.swift` | `TurnFace`, `TurnSessionsFace`, `TurnElsewhereLine`: turn values and quiet cross-conversation movement drawing |

public enum TurnPresentationPhase: String, CaseIterable, Sendable, Codable, Equatable {
    case acknowledged
    case working
    case tool
    case delegation
    case retrying
    case waiting
    case blocked
    case stalled
    case completed
    case failed
    case canceled
    case outcomeUnknown = "outcome_unknown"
    case waitingOnPerson = "waiting_on_person"

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .canceled, .outcomeUnknown, .waitingOnPerson:
            return true
        default:
            return false
        }
    }
}

public struct MacChatTurnIdentity: Sendable, Equatable, Codable {
    public let sessionId: String
    public let turnId: String

    public init(sessionId: String, turnId: String) {
        self.sessionId = sessionId
        self.turnId = turnId
    }
}

public struct MacChatTurnCardApproval: Sendable, Equatable, Codable {
    public let approvalId: String
    public let act: String
    public let reason: String?
    public var inputSummary: String? = nil
    public var requester: String? = nil
    public let outcome: ApprovalRequest.Outcome

    public init(approvalId: String, act: String, reason: String?, inputSummary: String? = nil,
                requester: String? = nil, outcome: ApprovalRequest.Outcome) {
        self.approvalId = approvalId
        self.act = act
        self.reason = reason
        self.inputSummary = inputSummary
        self.requester = requester
        self.outcome = outcome
    }

    public var isActionable: Bool { outcome == .pending }
}

extension MacChatTurnCardApproval {
    public var keepsCardVisible: Bool {
        switch outcome {
        case .pending, .expired, .unresolved: return true
        case .approved, .denied: return false
        }
    }
}

public struct MacChatTurnCardModel: Sendable, Equatable, Codable {
    public enum Tone: String, Sendable, Equatable, Codable {
        case working
        case attention
        case unresolved
        case failed
        case canceled
    }

    public let identity: MacChatTurnIdentity
    public let phase: TurnPresentationPhase
    public let title: String
    public let detail: String?
    public let delegateName: String?
    public let tone: Tone
    public let symbolName: String
    public let isTerminal: Bool
    public let showsLiveIndicator: Bool
    public let cancellationPending: Bool
    public let approval: MacChatTurnCardApproval?

    public let clock: Clock

    public let thinkingSince: Date?
    public let thoughtFor: TimeInterval?
    public let longStepTitle: String?

    public struct Clock: Equatable, Sendable, Codable {
        public let startedAt: Date
        public let endedAt: Date?
        public let lastMovementAt: Date
        public let isTerminal: Bool
        public let stepStartedAt: Date?

        public init(startedAt: Date, endedAt: Date?, lastMovementAt: Date, isTerminal: Bool, stepStartedAt: Date? = nil) {
            self.startedAt = startedAt
            self.endedAt = endedAt
            self.lastMovementAt = lastMovementAt
            self.isTerminal = isTerminal
            self.stepStartedAt = stepStartedAt
        }

        public static func wholeSeconds(_ interval: TimeInterval) -> TimeInterval {
            guard interval.isFinite, interval > 0 else { return 0 }
            return interval.rounded(.down)
        }

        public func elapsed(at instant: Date) -> TimeInterval {
            Self.wholeSeconds((endedAt ?? instant).timeIntervalSince(stepStartedAt ?? startedAt))
        }

        public func secondsSinceMovement(at instant: Date) -> TimeInterval? {
            isTerminal || stepStartedAt != nil ? nil : Self.wholeSeconds(instant.timeIntervalSince(lastMovementAt))
        }
    }

    public init(identity: MacChatTurnIdentity, phase: TurnPresentationPhase, title: String, detail: String?,
                delegateName: String?, tone: Tone, symbolName: String, isTerminal: Bool, showsLiveIndicator: Bool,
                cancellationPending: Bool, approval: MacChatTurnCardApproval?, clock: Clock,
                thinkingSince: Date?, thoughtFor: TimeInterval?, longStepTitle: String? = nil) {
        self.identity = identity
        self.phase = phase
        self.title = title
        self.detail = detail
        self.delegateName = delegateName
        self.tone = tone
        self.symbolName = symbolName
        self.isTerminal = isTerminal
        self.showsLiveIndicator = showsLiveIndicator
        self.cancellationPending = cancellationPending
        self.approval = approval
        self.clock = clock
        self.thinkingSince = thinkingSince
        self.thoughtFor = thoughtFor
        self.longStepTitle = longStepTitle
    }

    public var hasControls: Bool {
        !isTerminal || approval?.isActionable == true
    }

}

public enum MacChatTurnCardFormat {
    public static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0,
              let total = Int(exactly: seconds.rounded()) else { return "Duration unavailable" }
        if total < 60 { return "\(total)s" }
        if total < 3_600 {
            let minutes = total / 60
            let rest = total % 60
            return rest == 0 ? "\(minutes)m" : "\(minutes)m \(rest)s"
        }
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
    }

    public static func elapsedPhrase(_ seconds: TimeInterval, isTerminal: Bool) -> String {
        isTerminal ? "Ran for \(duration(seconds))" : "\(duration(seconds)) elapsed"
    }

    public static func metaLine(
        elapsed: TimeInterval,
        secondsSinceMovement: TimeInterval?,
        isTerminal: Bool,
        separator: String
    ) -> String {
        var parts = [elapsedPhrase(elapsed, isTerminal: isTerminal)]
        if let movement = movementPhrase(secondsSinceMovement) {
            parts.append(movement)
        }
        return parts.joined(separator: separator)
    }

    public static func movementPhrase(_ secondsSinceMovement: TimeInterval?) -> String? {
        guard let secondsSinceMovement,
              secondsSinceMovement >= TurnFace.movementNoticeAfter else {
            return nil
        }
        return "no movement for \(duration(secondsSinceMovement))"
    }
}

public struct TurnFace: FaceValue {
    public static let movementNoticeAfter: TimeInterval = 20
    public static let longStepAfter: TimeInterval = 30
    public let sessionID: String
    public let turnID: String?
    public let activeTurnID: String?
    public let phase: TurnPresentationPhase?
    public let isInFlight: Bool
    public let card: MacChatTurnCardModel?
    public let isBusy: Bool
    public let isStreaming: Bool
    public let isReplying: Bool
    public let isThinking: Bool
    public let liveLine: String?
    public let workPill: String?
    public let steps: [Step]
    public private(set) var preview: Preview?
    public let approvalStatus: String?
    public let nowOn: String?
    public let answering: String?
    public let plan: [PlanStep]

    public var isWorking: Bool { isBusy || isStreaming }
    public var isRunning: Bool { isWorking || isInFlight || phase.map { !$0.isTerminal } == true }

    func supersedesPreview(of previous: TurnFace) -> Bool {
        guard turnID != nil, phase?.isTerminal == false, card?.isTerminal != true,
              let old = previous.preview, let new = preview,
              old.imageData != nil, new.imageData != nil, old.imageError == nil, new.imageError == nil,
              old.updatedAt <= new.updatedAt else { return false }
        var prior = previous
        prior.preview = new
        return prior == self
    }

    public init(sessionID: String, turnID: String?, activeTurnID: String?, phase: TurnPresentationPhase?, isInFlight: Bool,
                card: MacChatTurnCardModel?, isBusy: Bool, isStreaming: Bool, isReplying: Bool, isThinking: Bool,
                liveLine: String?, workPill: String?, steps: [Step], preview: Preview?, approvalStatus: String?,
                nowOn: String? = nil, answering: String? = nil, plan: [PlanStep] = []) {
        self.sessionID = sessionID
        self.turnID = turnID
        self.activeTurnID = activeTurnID
        self.phase = phase
        self.isInFlight = isInFlight
        self.card = card
        self.isBusy = isBusy
        self.isStreaming = isStreaming
        self.isReplying = isReplying
        self.isThinking = isThinking
        self.liveLine = liveLine
        self.workPill = workPill
        self.steps = steps
        self.preview = preview
        self.approvalStatus = approvalStatus
        self.nowOn = nowOn
        self.answering = answering
        self.plan = plan
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID, turnID, activeTurnID, phase, isInFlight, card, isBusy, isStreaming, isReplying, isThinking
        case liveLine, workPill, steps, preview, approvalStatus, nowOn, answering, plan
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sessionID: try fields.decode(String.self, forKey: .sessionID),
            turnID: try fields.decodeIfPresent(String.self, forKey: .turnID),
            activeTurnID: try fields.decodeIfPresent(String.self, forKey: .activeTurnID),
            phase: try fields.decodeIfPresent(TurnPresentationPhase.self, forKey: .phase),
            isInFlight: try fields.decode(Bool.self, forKey: .isInFlight),
            card: try fields.decodeIfPresent(MacChatTurnCardModel.self, forKey: .card),
            isBusy: try fields.decode(Bool.self, forKey: .isBusy),
            isStreaming: try fields.decode(Bool.self, forKey: .isStreaming),
            isReplying: try fields.decode(Bool.self, forKey: .isReplying),
            isThinking: try fields.decode(Bool.self, forKey: .isThinking),
            liveLine: try fields.decodeIfPresent(String.self, forKey: .liveLine),
            workPill: try fields.decodeIfPresent(String.self, forKey: .workPill),
            steps: try fields.decode([Step].self, forKey: .steps),
            preview: try fields.decodeIfPresent(Preview.self, forKey: .preview),
            approvalStatus: try fields.decodeIfPresent(String.self, forKey: .approvalStatus),
            nowOn: try fields.decodeIfPresent(String.self, forKey: .nowOn),
            answering: try fields.decodeIfPresent(String.self, forKey: .answering),
            plan: try fields.decodeIfPresent([PlanStep].self, forKey: .plan) ?? []
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(sessionID, forKey: .sessionID)
        try fields.encodeIfPresent(turnID, forKey: .turnID)
        try fields.encodeIfPresent(activeTurnID, forKey: .activeTurnID)
        try fields.encodeIfPresent(phase, forKey: .phase)
        try fields.encode(isInFlight, forKey: .isInFlight)
        try fields.encodeIfPresent(card, forKey: .card)
        try fields.encode(isBusy, forKey: .isBusy)
        try fields.encode(isStreaming, forKey: .isStreaming)
        try fields.encode(isReplying, forKey: .isReplying)
        try fields.encode(isThinking, forKey: .isThinking)
        try fields.encodeIfPresent(liveLine, forKey: .liveLine)
        try fields.encodeIfPresent(workPill, forKey: .workPill)
        try fields.encode(steps, forKey: .steps)
        try fields.encodeIfPresent(preview, forKey: .preview)
        try fields.encodeIfPresent(approvalStatus, forKey: .approvalStatus)
        try fields.encodeIfPresent(nowOn, forKey: .nowOn)
        try fields.encodeIfPresent(answering, forKey: .answering)
        if !plan.isEmpty { try fields.encode(plan, forKey: .plan) }
    }

    public struct PlanStep: Codable, Sendable, Equatable, Identifiable {
        public enum State: String, Codable, Sendable { case pending, doing, done, dropped }

        public let id: String
        public let text: String
        public let state: State

        public init(id: String, text: String, state: State) {
            self.id = id
            self.text = text
            self.state = state
        }
    }

    public struct Step: Sendable, Equatable, Codable, Identifiable {
        public enum Outcome: String, Sendable, Equatable, Codable { case ok, refused, failed }
        public enum Disposition: String, Sendable, Equatable, Codable {
            case withdrawnBeforeStart, stoppedBeforeStart, effectsUnconfirmed, stopped, failedWithoutEffect, landed, noEffect, effectRecorded
        }
        public let id: String
        public let text: String
        public let outcome: Outcome?
        public let disposition: Disposition?
        public let isRunning: Bool
        public let startedAt: Date
        public let title: String?
        public init(id: String, text: String, outcome: Outcome?, isRunning: Bool, startedAt: Date, disposition: Disposition? = nil,
                    title: String? = nil) {
            self.id = id; self.text = text; self.outcome = outcome; self.isRunning = isRunning; self.startedAt = startedAt
            self.disposition = disposition
            self.title = title
        }
    }

    public struct Preview: Sendable, Equatable, Codable {
        public let imageData: Data?
        public let imageError: String?
        public let readText: String?
        public let caption: String
        public let updatedAt: Date
        public var isShowable: Bool { imageData != nil && !caption.isEmpty }

        public init(imageData: Data?, imageError: String? = nil, readText: String?, caption: String, updatedAt: Date) {
            self.imageData = imageData
            self.imageError = imageError
            self.readText = readText
            self.caption = caption
            self.updatedAt = updatedAt
        }
    }
}

public enum WindowFollowsPreference {
    public static let key = "NativeAgent.window.follows"
}

public struct TurnSessionsFace: FaceValue {
    public let activeTurnIDs: [String: String]
    public let inFlightTurnIDs: Set<String>
    public let streamingSessionIDs: Set<String>
    public var movements: [Movement]? = nil

    public struct Movement: Sendable, Equatable, Codable, Identifiable {
        public let identity: MacChatTurnIdentity
        public let runID: String?
        public let line: String
        public let isMoving: Bool
        public var id: String { identity.turnId }

        public init(identity: MacChatTurnIdentity, runID: String?, line: String, isMoving: Bool) {
            self.identity = identity
            self.runID = runID
            self.line = line
            self.isMoving = isMoving
        }
    }

    public func movements(outside sessionID: String) -> [Movement] {
        movements?.filter { $0.identity.sessionId != sessionID } ?? []
    }
    public init(activeTurnIDs: [String: String],
                inFlightTurnIDs: Set<String>, streamingSessionIDs: Set<String>) {
        self.activeTurnIDs = activeTurnIDs
        self.inFlightTurnIDs = inFlightTurnIDs
        self.streamingSessionIDs = streamingSessionIDs
    }
}

public struct TurnElsewhereLine: View {
    public let movements: [TurnSessionsFace.Movement]
    public let agentName: String
    public let open: (String) -> Void
    public let stop: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(movements: [TurnSessionsFace.Movement], agentName: String,
                open: @escaping (String) -> Void, stop: @escaping (String) -> Void) {
        self.movements = movements
        self.agentName = agentName
        self.open = open
        self.stop = stop
    }

    private var controlTarget: CGFloat {
        #if os(iOS)
        44
        #else
        28
        #endif
    }

    public var body: some View {
        if let first = movements.first {
            HStack(spacing: 8) {
                Button { open(first.identity.sessionId) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: first.isMoving ? "ellipsis" : "pause")
                            .symbolEffect(.pulse, options: .repeating, isActive: first.isMoving && !reduceMotion)
                        Text(agentName + " · " + first.line).lineLimit(1).truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, minHeight: controlTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Open the conversation where this turn is running")
                if movements.count > 1 {
                    Menu {
                        ForEach(movements) { movement in
                            Button(movement.line) { open(movement.identity.sessionId) }
                        }
                    } label: {
                        Text("+\(movements.count - 1)")
                            .frame(minWidth: controlTarget, minHeight: controlTarget)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Other open turns")
                }
                if first.runID != nil {
                    Button { stop(first.identity.sessionId) } label: {
                        Image(systemName: "stop.fill")
                            .frame(minWidth: controlTarget, minHeight: controlTarget)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Stop this turn")
                }
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("chat.turn-elsewhere")
        }
    }
}
