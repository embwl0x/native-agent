import Foundation
import NativeAgentShared
import Synchronization

// Blueprint: | `TurnPresentation.swift` | `TurnPresentationReducer`: bounded lifecycle evidence without payloads; only the agent's acts are steps, each one identity from start to end |

public enum TurnPresentationLifecycleEvent: Sendable, Equatable {
    case acknowledged
    case working(action: String?)
    case tool(id: String, name: String, action: String?)
    case delegation(delegate: String, action: String?)
    case retrying(action: String?)
    case waiting(action: String?)
    case blocked(reason: String?)
    case stalled(reason: String?)
    case completed(summary: String?)
    case failed(reason: String?)
    case canceled(reason: String?)
    case outcomeUnknown(reason: String?)
    case waitingOnPerson(action: String?)
}

public struct TurnPresentationActivity: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case ok
        case refused
        case failed
    }

    public let id: Int
    public let phase: TurnPresentationPhase
    public internal(set) var detail: String?
    public let delegateName: String?
    public internal(set) var outcome: Outcome?
    public internal(set) var disposition: TurnFace.Step.Disposition?
    public let unstartedID: String?
    public let occurredAt: Date
    public internal(set) var runningCall: String?
    public internal(set) var title: String?
    public internal(set) var link: String?
    package internal(set) var callID: String?
}

public struct TurnCallWriting: Sendable, Equatable {
    public let call: String
    public let bytes: Int

    public init(call: String, bytes: Int) {
        self.call = call
        self.bytes = bytes
    }

    public var line: String { "Writing \(call)" }

    public var detail: String {
        "\(line) · \(max(0, bytes).formatted()) \(bytes == 1 ? "byte" : "bytes")"
    }
}

public struct TurnPresentationModelCall: Sendable, Equatable {
    public typealias Observer = @Sendable (Turn) -> Void

    package enum Reply: Sendable {
        case conversation
        case helper
    }

    private let id: UUID
    public let model: String

    package init(id: UUID, model: String) {
        self.id = id
        self.model = model
    }

    package final class InFlight: TurnPart, Sendable {
        package static let unset: InFlight? = nil
        private let call = Mutex<TurnPresentationModelCall?>(nil)

        package init() {}

        package var current: TurnPresentationModelCall? { call.withLock { $0 } }

        package func start(_ modelCall: TurnPresentationModelCall) {
            call.withLock { $0 = modelCall }
        }

        package func end(_ id: UUID) {
            call.withLock { if $0?.id == id { $0 = nil } }
        }
    }
}

public struct TurnPresentationState: Sendable, Equatable {
    public internal(set) var phase: TurnPresentationPhase
    public internal(set) var startedAt: Date
    public internal(set) var lastMovementAt: Date
    public internal(set) var endedAt: Date?
    public internal(set) var currentAction: String?
    public internal(set) var delegateName: String?
    public internal(set) var activities: [TurnPresentationActivity]
    public internal(set) var stepCount = 0

    public internal(set) var streamedTextLength: Int
    public internal(set) var isWriting = false
    public internal(set) var firstReplyAt: Date? = nil
    public internal(set) var writing: TurnCallWriting? = nil
    public internal(set) var lastCallName: String? = nil
    public internal(set) var waitingOnUser: String? = nil
    public internal(set) var opens: String? = nil

    public var isTerminal: Bool { phase.isTerminal }
    public var words: String { isWriting ? "Writing the reply" : "Thinking" }

    public var runningStep: TurnPresentationActivity? {
        isTerminal ? nil : activities.last { $0.runningCall != nil }
    }

    public var presenceLine: String? {
        guard !isTerminal else { return nil }
        if firstReplyAt != nil {
            guard phase == .waiting, waitingOnUser == nil, writing == nil, runningStep == nil else { return nil }
            return currentAction
        }
        if let waitingOnUser { return "Waiting on you: \(waitingOnUser)" }
        if let writing { return writing.line }
        switch phase {
        case .acknowledged: return "Heard you"
        case .blocked: return currentAction.map { "Waiting on you: \($0)" } ?? "Waiting on you"
        default: return runningStep.flatMap { $0.title ?? $0.detail } ?? currentAction ?? words
        }
    }

    public init(startedAt: Date) {
        phase = .acknowledged
        self.startedAt = startedAt
        lastMovementAt = startedAt
        endedAt = nil
        currentAction = nil
        delegateName = nil
        activities = []
        streamedTextLength = 0
    }
}

public enum TurnPresentationReducer {
    public typealias AdditionalRedactor = @Sendable (String) -> String

    public static let textLimit = 1_000
    public static let detailHistoryLimit = 12

    public static func initialState(at instant: Date) -> TurnPresentationState {
        TurnPresentationState(startedAt: instant)
    }

    public static func reduce(
        _ state: TurnPresentationState,
        lifecycle event: TurnPresentationLifecycleEvent,
        at instant: Date,
        additionalRedactor: AdditionalRedactor? = nil
    ) -> TurnPresentationState {
        guard !state.isTerminal else { return state }

        let phase: TurnPresentationPhase
        var action: String? = nil
        var delegate: String? = nil
        var resetStreamLength = false
        var callName: String? = nil
        var callID: String? = nil
        switch event {
        case .acknowledged:
            guard state.phase == .acknowledged else { return state }
            phase = .acknowledged
        case .working(let detail):
            phase = .working
            action = detail
        case .tool(let id, let name, let detail):
            phase = .tool
            action = detail ?? ToolActivityPresentation.progress(name)
            callName = name
            callID = id
        case .delegation(let name, let detail):
            phase = .delegation
            action = detail
            delegate = name
        case .retrying(let detail):
            phase = .retrying
            action = detail
            resetStreamLength = true
        case .waiting(let detail):
            phase = .waiting
            action = detail
        case .blocked(let reason):
            phase = .blocked
            action = reason
        case .stalled(let reason):
            phase = .stalled
            action = reason
        case .completed(let summary):
            phase = .completed
            action = summary
        case .failed(let reason):
            phase = .failed
            action = reason
        case .canceled(let reason):
            phase = .canceled
            action = reason
        case .outcomeUnknown(let reason):
            phase = .outcomeUnknown
            action = reason
        case .waitingOnPerson(let detail):
            phase = .waitingOnPerson
            action = detail
        }
        return transition(
            state,
            phase: phase,
            action: action,
            delegate: delegate,
            callName: callName,
            callID: callID,
            at: instant,
            resetStreamLength: resetStreamLength,
            additionalRedactor: additionalRedactor
        )
    }

    public static func recordStreamProgress(
        _ state: TurnPresentationState,
        accumulatedUTF16Length: Int,
        at instant: Date
    ) -> TurnPresentationState {
        guard !state.isTerminal else { return state }
        let length = max(0, accumulatedUTF16Length)
        guard length != state.streamedTextLength else { return state }
        return transition(
            state,
            phase: .working,
            at: instant,
            streamedTextLength: length
        )
    }

    public static func recordThinking(_ state: TurnPresentationState, at instant: Date) -> TurnPresentationState {
        guard !state.isTerminal, state.runningStep == nil else { return recordMovement(state, writing: nil, at: instant) }
        var next = state
        next.phase = .working
        next.currentAction = nil
        next.opens = nil
        next.delegateName = nil
        next.writing = nil
        next.isWriting = false
        next.lastMovementAt = max(instant, state.lastMovementAt)
        return next
    }

    public static func recordMovement(
        _ state: TurnPresentationState,
        writing: TurnCallWriting?,
        at instant: Date,
        additionalRedactor: AdditionalRedactor? = nil
    ) -> TurnPresentationState {
        guard !state.isTerminal else { return state }
        var next = state
        next.lastMovementAt = max(instant, state.lastMovementAt)
        if next.phase == .acknowledged { next.phase = .working }
        if let writing, let call = sanitized(writing.call, additionalRedactor: additionalRedactor) {
            next.writing = TurnCallWriting(call: call, bytes: writing.bytes)
            next.lastCallName = call
        }
        return next
    }

    public static func recordActivity(
        _ state: TurnPresentationState,
        phase: TurnPresentationPhase,
        detail: String?,
        title: String? = nil,
        link: String? = nil,
        delegateName: String?,
        outcome: TurnPresentationActivity.Outcome? = nil,
        callName: String? = nil,
        callID: String? = nil,
        endsCall: Bool = false,
        disposition: TurnFace.Step.Disposition? = nil,
        unstartedID: String? = nil,
        at instant: Date,
        resetStreamLength: Bool = false,
        additionalRedactor: AdditionalRedactor? = nil
    ) -> TurnPresentationState {
        guard !state.isTerminal else { return state }
        return transition(
            state,
            phase: phase,
            action: detail,
            title: title,
            link: link,
            delegate: delegateName,
            outcome: outcome,
            callName: callName,
            callID: callID,
            endsCall: endsCall,
            disposition: disposition,
            unstartedID: unstartedID,
            at: instant,
            resetStreamLength: resetStreamLength,
            additionalRedactor: additionalRedactor
        )
    }

    public static func recordWaitingOnUser(
        _ state: TurnPresentationState,
        step: String,
        additionalRedactor: AdditionalRedactor? = nil
    ) -> TurnPresentationState {
        guard !state.isTerminal, let step = sanitized(step, additionalRedactor: additionalRedactor) else { return state }
        var next = state
        next.waitingOnUser = step
        return next
    }

    public static func sanitized(
        _ raw: String?,
        additionalRedactor: AdditionalRedactor? = nil
    ) -> String? {
        guard let raw else { return nil }
        var redacted = TurnSecretRedactor.redactText(raw)
        if let additionalRedactor {
            redacted = additionalRedactor(redacted)
        }
        let singleLine = redacted
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !singleLine.isEmpty else { return nil }
        guard singleLine.count > textLimit else { return singleLine }
        return String(singleLine.prefix(textLimit - 1)) + "…"
    }

    private static func transition(
        _ state: TurnPresentationState,
        phase: TurnPresentationPhase,
        action: String? = nil,
        title: String? = nil,
        link: String? = nil,
        delegate: String? = nil,
        outcome: TurnPresentationActivity.Outcome? = nil,
        callName: String? = nil,
        callID: String? = nil,
        endsCall: Bool = false,
        disposition: TurnFace.Step.Disposition? = nil,
        unstartedID: String? = nil,
        at instant: Date,
        streamedTextLength: Int? = nil,
        resetStreamLength: Bool = false,
        additionalRedactor: AdditionalRedactor? = nil
    ) -> TurnPresentationState {
        let safeAction = sanitized(action ?? callName.map { ToolActivityPresentation.progress($0) }, additionalRedactor: additionalRedactor)
        let safeDelegate = sanitized(delegate, additionalRedactor: additionalRedactor)
        let safeTitle = sanitized(title, additionalRedactor: additionalRedactor)
        let safeCall = sanitized(callName, additionalRedactor: additionalRedactor)
        let nextTextLength: Int
        if resetStreamLength {
            nextTextLength = 0
        } else if let streamedTextLength {
            nextTextLength = max(0, streamedTextLength)
        } else {
            nextTextLength = state.streamedTextLength
        }

        guard safeCall != nil || endsCall || unstartedID != nil
                || phase != state.phase
                || safeAction != state.currentAction
                || safeDelegate != state.delegateName
                || nextTextLength != state.streamedTextLength else {
            var next = state
            next.writing = nil
            return next
        }

        var next = state
        let movementAt = max(instant, state.lastMovementAt)
        if endsCall, let callID, let index = next.activities.firstIndex(where: { $0.callID == callID }) {
            next.activities[index].detail = safeAction ?? next.activities[index].detail
            next.activities[index].title = safeTitle ?? next.activities[index].title
            next.activities[index].link = outcome == .ok ? link : nil
            next.activities[index].outcome = outcome
            next.activities[index].disposition = disposition
            next.activities[index].runningCall = nil
            next.activities[index].callID = nil
        } else if safeCall != nil || endsCall || unstartedID != nil {
            next.stepCount += 1
            next.activities.append(TurnPresentationActivity(
                id: next.stepCount,
                phase: phase,
                detail: safeAction,
                delegateName: safeDelegate,
                outcome: outcome,
                disposition: disposition,
                unstartedID: unstartedID,
                occurredAt: movementAt,
                runningCall: safeCall,
                title: safeTitle,
                link: outcome == .ok ? link : nil,
                callID: safeCall == nil ? nil : callID
            ))
        }
        if endsCall || unstartedID != nil, next.activities.count > detailHistoryLimit,
           next.activities.count(where: { $0.runningCall == nil }) > detailHistoryLimit,
           let oldestFinished = next.activities.firstIndex(where: { $0.runningCall == nil }) {
            next.activities.remove(at: oldestFinished)
        }
        next.phase = phase
        next.lastMovementAt = movementAt
        next.endedAt = phase.isTerminal ? movementAt : nil
        next.currentAction = safeAction
        next.opens = phase == .waiting ? link : nil
        if let safeCall { next.lastCallName = safeCall }
        next.delegateName = safeDelegate
        if nextTextLength > state.streamedTextLength { next.isWriting = true }
        else if resetStreamLength || safeCall != nil || endsCall { next.isWriting = false }
        next.streamedTextLength = nextTextLength
        next.writing = nil
        if nextTextLength > 0, next.firstReplyAt == nil { next.firstReplyAt = movementAt }
        return next
    }
}
