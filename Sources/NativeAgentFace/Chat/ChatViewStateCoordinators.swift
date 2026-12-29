import AppKit
import NativeAgentShared
import Foundation
import SwiftUI

// Blueprint: | `ChatViewStateCoordinators.swift` | Composer clearance, one-shot clear, occurrence-preserving toasts that end with the conversation they belong to and are said to VoiceOver as each comes up where nothing else says them (`aloud`), and Shotgun's turn-steps face |

@Observable
@MainActor
final class ChatToastQueue {
    var current: String?

    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var conversation: String?
    @ObservationIgnored private var turn = 0
    private let displayDuration: TimeInterval
    private let aloud: Bool
    init(displayDuration: TimeInterval = 2.0, aloud: Bool = false) {
        self.displayDuration = max(0, displayDuration)
        self.aloud = aloud
    }

    func take(_ conversation: String) {
        guard self.conversation != conversation else { return }
        self.conversation = conversation
        queue = []
        turn += 1
        if current != nil { current = nil }
    }

    func show(_ message: String, from conversation: String) {
        guard self.conversation == conversation else { return }
        show(message)
    }

    func show(_ message: String) {
        queue.append(message)
        if current == nil { advance() }
    }

    private func advance() {
        guard !queue.isEmpty else { return }
        let next = queue.removeFirst()
        current = next
        if aloud { Aloud.say(next) }
        turn += 1
        let showing = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + displayDuration) {
            guard self.turn == showing else { return }
            self.current = nil
            self.advance()
        }
    }
}

@MainActor
@Observable
final class ChatComposerClearance {
    var measuredComposerHeight: CGFloat = 0
    var growth: CGFloat = 0

    func clearance(floor: CGFloat = 0) -> CGFloat {
        guard measuredComposerHeight > 0 else { return floor }
        let sane = min(measuredComposerHeight, NativeAgentShellLayout.composerClearanceMax)
        return max(floor, sane + NativeAgentShellLayout.composerClearanceMargin)
    }
}

struct ChatClearConfirmationState: Equatable {
    private(set) var sessionId: String?
    var isPresented: Bool { sessionId != nil }

    mutating func request(sessionId: String) {
        guard !isPresented else { return }
        self.sessionId = sessionId
    }

    mutating func cancel() {
        sessionId = nil
    }

    mutating func consumeConfirmation() -> String? {
        defer { cancel() }
        return sessionId
    }
}

struct ChatTurnStepsFace: View {
    @State private var activityTarget: WorkDetailTarget?
    private struct TurnReading: Equatable {
        let id: String
        let isLive: Bool
        let ending: TurnPresentationPhase?
        let settledSteps: [TurnFace.Step]
    }

    private struct Reading: Equatable {
        let turnID: String
        var face: PartFace
        var levers: [PartFace.Section]
        var ending: TurnPresentationPhase? = nil
    }

    private enum FooterFocus: Hashable { case pin, dismiss }

    let sessionID: String
    var horizontalInset: CGFloat = NativeAgentShellLayout.roomGutter
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = ChatComposerTray.gap
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }
    @FocusState private var footerFocus: FooterFocus?
    @State private var shown: Reading?
    @State private var session = FacePageSession()

    var body: some View {
        let turn = appModel.turnPart("turnStepsReading", for: sessionID) { face -> TurnReading? in
            guard let face, let id = face.turnID else { return nil }
            let ending = face.phase.flatMap { $0.isTerminal ? $0 : nil }
            return TurnReading(id: id, isLive: face.activeTurnID == id && face.phase?.isTerminal == false,
                               ending: ending, settledSteps: ending == nil ? [] : face.steps)
        }
        let snapshot = chatPageIsVisible && !sessionID.isEmpty
            ? appModel.face.slot(.page(PageFaceKey.turnSteps(sessionID))).value(as: PartFaceSnapshot.self) : nil
        let live = snapshot.flatMap { $0.part == turn?.id && turn?.isLive == true ? $0 : nil }
        let reading = chatPageIsVisible ? shown : nil
        VStack(spacing: ChatComposerTray.gap) {
            if let shown = reading {
                card(shown, live: live, turn: turn, held: session)
                    .id(shown.turnID)
                    .transition(NativeAgentMotion.reveal(reduceMotion: reduceMotion, anchor: .bottom))
                    .padding(.horizontal, horizontalInset)
                    .padding(.top, topInset)
                    .padding(.bottom, bottomInset)
            }
        }
        .animation(reduceMotion ? NativeAgentMotion.crossfade : NativeAgentMotion.spring, value: reading?.turnID)
        .onChange(of: chatPageIsVisible) { _, visible in if !visible { replace(with: nil) } }
        .onChange(of: live, initial: true) { _, next in update(next, turn: turn) }
        .onChange(of: turn) { _, next in update(live, turn: next) }
        .onChange(of: session.interactsWithText) { _, _ in update(live, turn: turn) }
        .onChange(of: holdsDissolution) { _, _ in update(live, turn: turn) }
        .workDetail($activityTarget)
    }

    private var holdsDissolution: Bool { footerFocus != nil || session.holdsDissolution }

    private func card(_ reading: Reading, live: PartFaceSnapshot?, turn: TurnReading?, held: FacePageSession) -> some View {
        let active = reading.turnID == live?.part
        let shape = RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous)
        let operation = held.operation(for: reading.turnID)
        var face = reading.face
        if active || operation != nil {
            face.sections += reading.levers.map { section in
                var section = section
                section.rows = section.rows.map { row in
                    var row = row
                    if !active { row.actions = nil }
                    if let outcome = operation?.outcome, outcome.accepted, !outcome.unresolved { row.detail = outcome.words }
                    return row
                }
                return section
            }
        }
        let door: any FaceDoor = if active || operation != nil {
            appModel.pageDoor(page: PageFaceKey.turnSteps(sessionID), open: { MacFaceLinks.open($0, appModel, card: $activityTarget) })
        } else { ReadOnlyFaceDoor { MacFaceLinks.open($0, appModel, card: $activityTarget) } }
        let contents = FaceView(face: face, door: door, session: held, inline: true)
        let pinLabel = held.isPinned ? (active ? "Follow live" : "Release") : "Keep open"
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            contents
            HStack {
                Text(active ? "Turn steps" : Self.endLabel(reading.ending, pinned: held.isPinned))
                    .foregroundStyle(ShellInk.quiet)
                    .lineLimit(1)
                Spacer()
                Button(pinLabel) {
                    held.isPinned.toggle()
                    update(live, turn: turn)
                }
                .focused($footerFocus, equals: .pin)
                if !active {
                    Button("Dismiss") { replace(with: live) }
                        .focused($footerFocus, equals: .dismiss)
                        .disabled(operation.map { $0.outcome == nil || $0.checking } == true)
                }
            }
            .font(ShellType.caption)
            .buttonStyle(.shellPlain)
        }
        .padding(NativeAgentSpacing.md)
        .houseInset(in: shape)
        .contentShape(shape)
        .onHover { held.isHovering = $0 }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("chat.turn.steps")
    }

    private func update(_ live: PartFaceSnapshot?, turn: TurnReading?) {
        guard var reading = shown else { replace(with: live); return }
        if reading.turnID == live?.part {
            if !session.isPinned, !session.interactsWithText, let live, let face = live.drawnFace {
                reading.face = face
                reading.levers = live.levers ?? []
                if shown != reading { shown = reading }
            }
            return
        }
        guard holdsDissolution else { replace(with: live); return }
        if let turn, turn.id == reading.turnID, let ending = turn.ending {
            reading.ending = ending
            if !session.isPinned {
                let rows = PartFace.turnSteps(turn.settledSteps).allRows
                let final = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
                let shownRows = reading.face.allRows
                let shownIDs = Set(shownRows.map(\.id))
                reading.face.sections[0].rows = shownRows.map { final[$0.id] ?? $0 } + rows.filter { !shownIDs.contains($0.id) }
            }
        }
        if !session.isPinned {
            reading.face.sections[0].rows = reading.face.allRows.map { row in
                guard row.tone == .live else { return row }
                return .init(id: row.id, title: row.title, value: "Outcome unconfirmed", tone: .attention)
            }
        }
        if shown != reading { shown = reading }
    }

    private func replace(with live: PartFaceSnapshot?) {
        guard shown != nil || live != nil else { return }
        footerFocus = nil
        session = FacePageSession()
        shown = live.flatMap { snapshot in
            snapshot.drawnFace.map { Reading(turnID: snapshot.part, face: $0, levers: snapshot.levers ?? []) }
        }
    }

    private static func endLabel(_ phase: TurnPresentationPhase?, pinned: Bool) -> String {
        let label: String = switch phase {
        case .completed?: "Finished"
        case .canceled?: "Stopped"
        case .failed?: "Turn failed"
        case .outcomeUnknown?: "Outcome unconfirmed"
        case .waitingOnPerson?: "Waiting on you"
        default: "Live updates ended"
        }
        return pinned ? label + " · Last live reading" : label
    }
}
