import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `WaitingCard.swift` | What waits on the user, above the composer: the Inbox's own rows one at a time with their answers the full width of the hand, one line while the user is typing, gone when the row is answered here or anywhere, and nothing at all when nothing waits |

struct WaitingCard: View {
    private struct Confirming {
        let row: String
        let action: PartFace.Action
    }

    let isTyping: Bool
    let transcript: MobileTranscriptHandle
    @Environment(\.dynamicTypeSize) private var textSize
    @AccessibilityFocusState private var question: String?
    @State private var opening = false
    @State private var viewer = UUID()
    @State private var aside: [String] = []
    @State private var confirming: Confirming?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let sync = iCloudSyncEngine.shared
    private var session: FacePageSession { sync.pageSessions.page("inbox") }

    static func rows(_ sync: iCloudSyncEngine) -> [PartFace.Row] {
        let sections = sync.faces["inbox"]?.drawnFace?.sections ?? []
        let session = sync.pageSessions.page("inbox")
        return ["waiting", "went-wrong"].flatMap { id in sections.filter { $0.id == id }.flatMap(\.rows) }.filter { row in
            !session.isDecided(row) && !answers(row).isEmpty
        }
    }

    private static func answers(_ row: PartFace.Row) -> [PartFace.Action] {
        (row.cardAnswers ?? []).filter { $0.unavailable == nil && $0.runs(from: "phone") && $0.call != nil }
    }

    var body: some View {
        let rows = Self.rows(sync)
        let ordered = rows.filter { !aside.contains($0.id) } + aside.compactMap { id in rows.first { $0.id == id } }
        Group {
            if let row = ordered.first {
                Group {
                    if isTyping { line(row, of: rows.count) } else { card(row, of: rows.count) }
                }
                .id(row.id)
                .transition(NativeAgentMotion.reveal(reduceMotion: reduceMotion, anchor: .bottom))
            }
        }
        .onChange(of: ordered.first?.id) { old, next in
            if let next, opening || (old != nil && question == old) {
                question = next
            } else if let row = ordered.first, old == nil, transcript.controller?.isSeen == true {
                MobileTranscriptController.announce("Waiting on you. " + row.title)
            }
            opening = false
        }
        .onChange(of: isTyping) { _, typing in
            if opening && !typing { question = ordered.first?.id }
            opening = false
        }
        .animation(NativeAgentMotion.spring, value: ordered.first?.id)
        .animation(NativeAgentMotion.spring, value: isTyping)
        .onAppear {
            session.attach(viewer)
            session.notice = { SystemToastCenter.shared.push(success: $0) }
        }
        .onDisappear { session.detach(viewer) }
    }

    private func item(_ row: PartFace.Row) -> FaceItemID { FaceItemID(section: "waiting-card", row: row.id) }

    private func line(_ row: PartFace.Row, of count: Int) -> some View {
        Button {
            opening = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        } label: {
            HStack(spacing: NativeAgentSpacing.sm) {
                Circle().fill(AlivePalette.needsYouFill).frame(width: AliveMetrics.dot, height: AliveMetrics.dot).accessibilityHidden(true)
                Text(row.title).font(.footnote.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if count > 1 { Text("\(count)").font(.footnote.monospacedDigit()).foregroundStyle(AlivePalette.secondary) }
            }
            .foregroundStyle(AlivePalette.text)
            .padding(.horizontal, NativeAgentSpacing.lg)
            .frame(minHeight: AliveMetrics.titleRow)
            .aliveGlass(in: Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Waiting on you: " + row.title)
        .accessibilityHint("Shows the answers")
    }

    private func card(_ row: PartFace.Row, of count: Int) -> some View {
        let asked = confirming.flatMap { $0.row == row.id && Self.answers(row).contains($0.action) ? $0.action : nil }
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: NativeAgentSpacing.sm))
                : AnyLayout(HStackLayout(alignment: .top, spacing: NativeAgentSpacing.sm))
            layout {
                PhoneOpens(PhoneThing(.page(.row(page: "inbox", row: row.id)))) { words(row) }
                    .accessibilityHint("Opens it whole")
                    .accessibilityFocused($question, equals: row.id)
                if count > 1 {
                    Button("Next of \(count)") { setAside(row.id) }
                        .buttonStyle(.plain)
                        .font(.footnote)
                        .foregroundStyle(AlivePalette.secondary)
                        .frame(minHeight: AliveMetrics.titleRow, alignment: .top)
                        .accessibilityHint("Leaves this one waiting and shows the next")
                }
            }
            foot(row)
        }
        .padding(NativeAgentSpacing.lg)
        .frame(maxWidth: NativeAgentSpacing.chatRoomWidth)
        .aliveGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .accessibilityElement(children: .contain)
        .onChange(of: asked) { _, asked in if asked == nil { confirming = nil } }
        .confirmationDialog(asked?.label ?? "", isPresented: Binding(get: { asked != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: asked) { action in
            Button(action.label, role: action.role == .destructive ? .destructive : nil) { give(action, to: row) }
        } message: { action in Text(action.confirm ?? "") }
    }

    private func words(_ row: PartFace.Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title).font(.body.weight(.semibold)).foregroundStyle(AlivePalette.text).lineLimit(textSize.isAccessibilitySize ? nil : 3)
            if let detail = row.detail.trimmedNonEmpty {
                Text(detail).font(.subheadline).foregroundStyle(AlivePalette.secondary).lineLimit(textSize.isAccessibilitySize ? nil : 5)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func foot(_ row: PartFace.Row) -> some View {
        let item = item(row)
        if session.unsureElsewhere(item, row) || session.unsure(item) != nil {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                Text("Not sure your answer reached the Mac.").font(.footnote).foregroundStyle(AlivePalette.secondary)
                answer("Check", isLead: true) {
                    if session.unsure(item) != nil { session.check(item, door: door) } else { session.checkDecision(item, row, door: door) }
                }
            }
        } else if let standing = session.deciding(item, row) {
            Text(standing).font(.footnote).foregroundStyle(AlivePalette.secondary)
                .frame(maxWidth: .infinity, minHeight: AliveMetrics.titleRow, alignment: .leading)
        } else {
            let answers = Self.answers(row)
            if let refusal = session.trouble(item) {
                Text(refusal.message).font(.footnote).foregroundStyle(AlivePalette.trouble)
            }
            if let primary = row.cardAnswers?.first(where: { $0.role == .primary && !$0.runs(from: "phone") }),
               let place = primary.doorWords {
                Text("Choose “" + primary.label + "” on your " + place + ".")
                    .font(.footnote.weight(.medium)).foregroundStyle(AlivePalette.secondary)
            }
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize, answers.count < 3 { HStack(spacing: NativeAgentSpacing.sm) { buttons(answers, of: row) } }
                VStack(spacing: NativeAgentSpacing.sm) { buttons(answers, of: row) }
            }
            .disabled(session.busy(item))
        }
    }

    private func buttons(_ answers: [PartFace.Action], of row: PartFace.Row) -> some View {
        let lead = row.cardAnswers?.first { $0.role == .primary }?.id ?? answers.first?.id
        return ForEach(answers) { action in
            answer(action.label, isLead: action.id == lead) {
                if action.confirm == nil { give(action, to: row) } else { confirming = Confirming(row: row.id, action: action) }
            }
        }
    }

    private func answer(_ words: String, isLead: Bool, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(words)
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .padding(.vertical, NativeAgentSpacing.xs)
                .foregroundStyle(isLead ? AlivePalette.onNeedsYou : AlivePalette.text)
                .padding(.horizontal, NativeAgentSpacing.md)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(isLead ? AlivePalette.needsYouFill : AlivePalette.softFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func give(_ action: PartFace.Action, to row: PartFace.Row) {
        session.submit(item(row), row: row.id, action: action.id, value: nil, call: action.call, door: door)
    }

    private func setAside(_ id: String) {
        opening = true
        aside.removeAll { $0 == id }
        aside.append(id)
    }

    private var door: ClosureFaceDoor { MobileRemoteFaceDoor.make(page: "inbox") { _ in } }
}
