import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptTurnLine.swift` | `TranscriptTurnLine`: for the whole running turn the conversation ends in one line of what the agent is doing (mark, words, elapsed, trail, glimpse, the steps it opens, Stop), its plan beneath; a withdrawal still unsettled when the turn ends stays readable with its Check |

@MainActor @Observable
final class TranscriptTurnLineBox {
    struct Traits: Equatable {
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let controlActiveState: ControlActiveState
        let hud: Bool

        init(_ environment: EnvironmentValues) {
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            reduceMotion = environment.accessibilityReduceMotion
            reduceTransparency = environment.accessibilityReduceTransparency
            controlActiveState = environment.controlActiveState
            hud = environment.hudInk
        }
    }

    var sessionID = ""
    var scale: CGFloat = 1
    var active = true
    var environment: EnvironmentValues?
    @ObservationIgnored var traits: Traits?
    @ObservationIgnored var report: (TranscriptTurnLine.Report) -> Void = { _ in }
}

final class TranscriptTurnLineHost: NSHostingView<TranscriptTurnLineRoot> {
    var passes = true

    override func hitTest(_ point: NSPoint) -> NSView? {
        passes ? nil : super.hitTest(point)
    }
}

struct TranscriptTurnLineRoot: View {
    let box: TranscriptTurnLineBox
    let appModel: AppModel

    var body: some View {
        if let environment = box.environment {
            TranscriptTurnLine(box: box)
                .environment(\.chatPageIsVisible, box.active)
                .environment(appModel)
                .environment(\.self, environment)
        }
    }
}

struct TranscriptTurnLine: View {
    struct Report: Equatable {
        var session = ""
        var shown = false
        var height: CGFloat = 0
    }

    struct Levers: Equatable {
        let turn: String
        let sections: [PartFace.Section]
    }

    struct Held {
        let levers: Levers
        let session: FacePageSession
    }

    let box: TranscriptTurnLineBox
    @Environment(AppModel.self) private var appModel
    @State private var height: CGFloat = 0
    @State private var opened: Int?
    @State private var steps = FacePageSession()
    @State private var levers: Levers?
    @State private var held: Held?

    var body: some View {
        let session = box.sessionID
        let reading = appModel.turnPart("transcript.turnLine", for: session) { TranscriptTurnLineReading($0) }
        let holding = held.map { Self.unsettled($0.session) } ?? false
        let shown = reading.running || holding
        let report = Report(session: session, shown: shown, height: shown ? height : 0)
        VStack(alignment: .leading, spacing: 0) {
            if reading.running {
                TranscriptTurnLineRow(reading: reading, session: session, scale: box.scale, opened: $opened)
                if !reading.plan.isEmpty {
                    TranscriptTurnPlan(rows: reading.plan, scale: box.scale)
                }
                if let opened {
                    TranscriptTurnSteps(session: session, turnID: reading.turnID, scale: box.scale, rowsAtOpen: opened,
                                        steps: steps, levers: $levers)
                }
            }
            if holding, let held {
                TranscriptTurnHeld(held: held, session: session, scale: box.scale) { self.held = nil }
            }
        }
        .padding(.top, shown ? NativeAgentSpacing.lg : 0)
        .padding(.horizontal, TranscriptMetrics.gutter)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: report, initial: true) { _, next in box.report(next) }
        .onChange(of: reading.turnID) { _, _ in retire() }
        .onChange(of: reading.running) { _, running in if !running { retire() } }
        .onChange(of: session) { _, _ in forget() }
        .onChange(of: holding) { _, still in if !still { held = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What I am doing")
        .accessibilityIdentifier("chat.turn.line")
    }

    private func retire() {
        if let levers, Self.unsettled(steps) { held = Held(levers: levers, session: steps) }
        steps = FacePageSession()
        levers = nil
        opened = nil
    }

    private func forget() {
        held = nil
        steps = FacePageSession()
        levers = nil
        opened = nil
    }

    static func unsettled(_ session: FacePageSession) -> Bool {
        session.operations.values.contains { $0.checking || $0.outcome == nil || $0.outcome?.unresolved == true }
    }
}

enum TranscriptTurnType {
    static let mark: CGFloat = 12

    static func font(_ size: CGFloat, scale: CGFloat) -> Font {
        Font(TranscriptLook.Mac.font(size, scale: scale) as CTFont)
    }

    static func line(_ size: CGFloat, scale: CGFloat) -> CGFloat {
        let font = TranscriptLook.Mac.font(size, scale: scale)
        return ceil(font.ascender - font.descender + font.leading)
    }
}

struct TranscriptTurnLineReading: Equatable {
    struct PlanRow: Equatable, Identifiable {
        enum State: Equatable { case pending, doing, done, dropped }
        let id: String
        let text: String
        let state: State
    }

    struct Mark: Equatable, Identifiable {
        enum Kind: Equatable { case ok, refused, failed, unconfirmed, pending, doing, dropped }
        let id: String
        let kind: Kind
    }

    static let trailCap = 12

    var running = false
    var turnID = ""
    var needsYou = false
    var stopping = false
    var doing = ""
    var count: String?
    var aside: String?
    var clock: MacChatTurnCardModel.Clock?
    var stalledPhase = false
    var plan: [PlanRow] = []
    var trail: [Mark] = []
    var trailHidden = 0
    var stepCount = 0

    init(_ turn: TurnFace?) {
        guard let turn, turn.isRunning, turn.phase?.isTerminal != true else { return }
        running = true
        turnID = turn.turnID ?? ""
        let card = turn.card
        clock = card?.clock
        stalledPhase = turn.phase == .stalled
        stepCount = turn.steps.count
        if card?.approval?.isActionable == true {
            needsYou = true
            doing = card?.title ?? "Waiting on you"
            aside = card?.approval?.inputSummary
        } else if card?.cancellationPending == true {
            stopping = true
            doing = "Stopping"
        } else {
            doing = Self.words(turn)
            aside = turn.answering
        }
        plan = turn.plan.map { step in
            let state: PlanRow.State = switch step.state {
            case .pending: .pending
            case .doing: .doing
            case .done: .done
            case .dropped: .dropped
            }
            return PlanRow(id: step.id, text: step.text, state: state)
        }
        guard !plan.isEmpty else {
            let finished = Array(turn.steps.filter { !$0.isRunning }.reversed())
            trailHidden = max(0, finished.count - Self.trailCap)
            trail = finished.suffix(Self.trailCap).map { step in
                let kind: Mark.Kind = switch step.outcome {
                case .ok?: .ok
                case .refused?: .refused
                case .failed?: .failed
                case nil: .unconfirmed
                }
                return Mark(id: step.id, kind: kind)
            }
            return
        }
        trail = plan.map { row in
            let kind: Mark.Kind = switch row.state {
            case .pending: .pending
            case .doing: .doing
            case .done: .ok
            case .dropped: .dropped
            }
            return Mark(id: row.id, kind: kind)
        }
        let current = plan.firstIndex { $0.state == .doing }
        let reached = current.map { $0 + 1 } ?? plan.filter { $0.state != .pending }.count
        count = "\(reached) of \(plan.count)"
        if !needsYou, !stopping, let current { doing = plan[current].text }
    }

    private static func words(_ turn: TurnFace) -> String {
        if turn.phase == .waiting || turn.phase == .retrying { return turn.card?.detail ?? "Waiting" }
        if let error = turn.preview?.imageError, belongsToStep(turn.preview, turn) { return error }
        return turn.liveLine ?? "Working"
    }

    static func belongsToStep(_ preview: TurnFace.Preview?, _ turn: TurnFace) -> Bool {
        guard let preview, let step = turn.steps.first(where: \.isRunning) else { return false }
        return preview.updatedAt >= step.startedAt
    }

    var words: String {
        [doing, count, aside].compactMap { $0 }.joined(separator: " · ")
    }

    var stillSince: Date? {
        guard !needsYou, !stopping, let clock, !clock.isTerminal else { return nil }
        return stalledPhase || clock.stepStartedAt == nil ? clock.lastMovementAt : nil
    }

    var stallsAt: Date? {
        guard let since = stillSince else { return nil }
        return stalledPhase ? since : since.addingTimeInterval(TurnFace.movementNoticeAfter)
    }

    func stalled(at instant: Date) -> Bool {
        stallsAt.map { instant >= $0 } ?? false
    }

    func elapsed(at instant: Date) -> TimeInterval? {
        clock.map { MacChatTurnCardModel.Clock.wholeSeconds(($0.endedAt ?? instant).timeIntervalSince($0.startedAt)) }
    }
}

struct TranscriptTurnClock: TimelineSchedule {
    let from: Date
    let until: Date?

    func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var next = from.addingTimeInterval(max(0, start.timeIntervalSince(from).rounded(.down)))
        var ended = false
        return AnyIterator {
            guard !ended else { return nil }
            if let until, next >= until {
                ended = true
                return until
            }
            defer { next = next.addingTimeInterval(1) }
            return next
        }
    }
}
