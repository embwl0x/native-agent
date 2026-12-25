import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptTurnLine.swift` | `TranscriptTurnLine`: for the whole running turn the conversation ends in one line of what the agent is doing (mark, words, elapsed, trail, glimpse, the steps it opens, sign-in while waiting for an account); the model answering is in its help; a withdrawal still unsettled when the turn ends stays readable with its Check |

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
    var riding: CGFloat?
    var environment: EnvironmentValues?
    @ObservationIgnored var traits: Traits?
    @ObservationIgnored var report: (TranscriptTurnLine.Report) -> Void = { _ in }
    @ObservationIgnored var goToLatest: () -> Void = {}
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
            let rides = box.riding != nil
            TranscriptTurnLine(box: box)
                .mask(alignment: .top) { Rectangle().frame(height: box.riding) }
                .background {
                    ZStack {
                        if rides {
                            Color.clear
                                .contentShape(Rectangle())
                                .houseSurface(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous),
                                              interactive: true, opaqueFill: NativeAgentShell.room)
                                .transition(.opacity)
                        }
                    }
                    .padding(.top, NativeAgentSpacing.lg - NativeAgentSpacing.xs)
                    .animation(Animation.respecting(NativeAgentMotion.crossfade, reduceMotion: environment.accessibilityReduceMotion),
                               value: rides)
                }
                .gesture(TapGesture().onEnded { box.goToLatest() }, including: rides ? .all : .subviews)
                .accessibilityActions {
                    if rides { Button("Jump to latest") { box.goToLatest() } }
                }
                .hudWords(environment.hudInk)
                .faceStage(\.chatStage, shown: box.active)
                .environment(appModel)
                .environment(\.self, environment)
        }
    }
}

struct TranscriptTurnLine: View {
    struct Report: Equatable {
        var session = ""
        var shown = false
        var running = false
        var height: CGFloat = 0
        var row: CGFloat = 0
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
    @State private var rowHeight: CGFloat = 0
    @State private var opened: Int?
    @State private var steps = FacePageSession()
    @State private var levers: Levers?
    @State private var held: Held?

    var body: some View {
        let session = box.sessionID
        let reading = appModel.turnPart("transcript.turnLine", for: session) { TranscriptTurnLineReading($0) }
        let holding = held.map { Self.unsettled($0.session) } ?? false
        let shown = reading.running || holding
        let report = Report(session: session, shown: shown, running: reading.running, height: shown ? height : 0,
                            row: reading.running ? NativeAgentSpacing.lg + rowHeight : 0)
        VStack(alignment: .leading, spacing: 0) {
            if reading.running {
                TranscriptTurnLineRow(reading: reading, session: session, scale: box.scale, opened: $opened)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = $0 }
                if reading.opens == "page:providers" {
                    accountWait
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

    private var accountWait: some View {
        let readiness = appModel.providerReadiness
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            AccountSignInList(offered: readiness == .needsConnection)
            if readiness == .needsChatModel {
                Button("Choose a Chat model") { MacFaceLinks.open("page:providers", appModel) }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.labelMedium)
            }
        }
        .padding(.leading, TranscriptTurnType.mark + NativeAgentSpacing.sm)
        .modifier(FaceObservation(demand: .key(.settings)))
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
    struct Mark: Equatable, Identifiable {
        let id: String
        let outcome: TurnFace.Step.Outcome?
    }

    static let trailCap = 12

    var running = false
    var turnID = ""
    var activity = AgentActivity(.rest)
    var doing = ""
    var aside: String?
    var answering: String?
    var opens: String?
    var clock: MacChatTurnCardModel.Clock?
    var trail: [Mark] = []
    var trailHidden = 0
    var trailSpoken = ""
    var stepCount = 0

    init(_ turn: TurnFace?) {
        guard let turn, turn.isRunning, turn.phase?.isTerminal != true, let activity = AgentActivity.turn(turn) else { return }
        running = true
        turnID = turn.turnID ?? ""
        self.activity = activity
        let card = turn.card
        clock = card?.clock
        stepCount = turn.steps.count
        switch activity.kind {
        case .stopping:
            doing = "Stopping"
        case .needsYou:
            doing = card?.title ?? "Waiting on you"
            aside = card?.approval?.inputSummary
        default:
            doing = Self.words(turn)
            opens = turn.card?.opens
            answering = turn.answering
        }
        var done = 0, refused = 0, failed = 0, unconfirmed = 0
        for step in turn.steps where !step.isRunning {
            switch step.outcome {
            case .ok?: done += 1
            case .refused?: refused += 1
            case .failed?: failed += 1
            case nil: unconfirmed += 1
            }
            if trail.count < Self.trailCap { trail.append(Mark(id: step.id, outcome: step.outcome)) }
            else { trailHidden += 1 }
        }
        trail.reverse()
        trailSpoken = [("done", done), ("refused", refused), ("failed", failed), ("unconfirmed", unconfirmed)]
            .compactMap { $0.1 > 0 ? "\($0.1) \($0.0)" : nil }.joined(separator: ", ")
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

    func still(at instant: Date) -> Bool {
        activity.kind(at: instant) == .still
    }

    func doing(at instant: Date) -> String {
        still(at: instant) ? "No movement" : doing
    }

    func words(at instant: Date) -> String {
        var said = doing(at: instant)
        if still(at: instant), let since = activity.stillSince, let clock {
            said = "No movement since " + since.formatted(date: .omitted, time: .standard)
                + "; the turn began at " + clock.startedAt.formatted(date: .omitted, time: .standard)
        }
        return [said, aside, answering].compactMap { $0 }.joined(separator: " · ")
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
