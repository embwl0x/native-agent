import NativeAgentShared
import SwiftUI
// Blueprint: | `HUDWatchLines.swift` | The card's own lines, under what the agent is doing: a reply not yet reached, opening at the answer, then a line per view that rests there, its title and what it says now in the card's ink (what turned first, then the order they were asked in), past three the rest folded into a count that opens in place; the lines come and go on the one glide the places' folds use (`HUDPlacesFold`), and while the pointer is on the card only what the user asked for there adds, removes or reorders a line, the rest standing when it leaves; each read under a demand of its own that is no look (`FaceDemand.line`), drawn or folded, and told to the HUD with which results fit whole, a clipped completion giving way to a fresh one; a click opens the view and puts it back, its menu takes it out or stops the watch |

struct HUDWatchLines: View {
    private static let most = 3
    @Environment(AppModel.self) private var appModel
    @Environment(\.faceDrawing) private var drawing
    @Environment(\.hudFeel) private var feel
    private var pointed: Bool { drawing.shown && feel?.owns == true }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var whole = false
    @State private var issues: [String: String] = [:]
    @State private var stood = Drawn()
    @State private var asked = false
    @State private var measured: [String: HUDLineFit] = [:]
    @State private var clipped: [String: HUDWatched] = [:]

    private struct Drawn: Equatable {
        struct Rows: Equatable {
            var reply: HUDReply?
            var pages: [String] = []
            var past = 0
            var whole = false
        }

        var lines: [String: HUDWatched] = [:]
        var rows = Rows()
    }

    var body: some View {
        let pages = HUDController.shared.watches.map(\.page)
        let drawn = drawn(pages)
        let rows = stood.rows
        HUDPlacesFold(open: rows.reply != nil || !rows.pages.isEmpty) { lines(rows) }
        .background {
            ForEach(pages, id: \.self) { page in
                Color.clear.modifier(FaceObservation(demand: .line(page), reported: Binding(get: { issues[page] }, set: { issues[page] = $0 })))
            }
        }
        .onPreferenceChange(HUDLineFit.Widths.self) { measured = $0 }
        .onChange(of: measured) { _, fits in
            for (page, fit) in fits where fit.line == drawn.lines[page] {
                clipped[page] = !fit.whole && fit.line.line.tone == .done ? fit.line : nil
            }
            report(drawn.lines)
        }
        .onChange(of: drawn, initial: true) { _, now in stand(now) }
        .onChange(of: pointed) { _, owns in
            guard !owns else { return }
            asked = false
            stand(drawn)
        }
        .onDisappear { HUDController.shared.replyShown = nil }
        .onChange(of: pages) { _, now in issues = issues.filter { now.contains($0.key) } }
    }

    private func lines(_ rows: Drawn.Rows) -> some View {
        let hud = HUDController.shared
        return VStack(alignment: .leading, spacing: 0) {
            if let reply = rows.reply {
                let current = hud.replyWaiting == reply
                HUDLineRow(title: hud.title(of: .chat), words: current ? "A new answer" : "No longer waiting",
                           tone: current ? .live : .quiet, hint: current ? "Goes to the answer" : "") {
                    asked = true
                    hud.showAnswer(reply)
                }
                .disabled(!current)
            }
            ForEach(rows.pages, id: \.self) { page in
                if let line = stood.lines[page] {
                    HUDLineRow(page: page, line: line, title: line.title, words: line.readable ? line.line.words : "I can\u{2019}t read this now",
                               tone: line.readable ? line.line.tone : .quiet,
                               hint: hud.visit?.page == page ? "Puts it back in the card" : "Opens it beside the card") { hud.toggleLine(page) }
                        .contextMenu { menu(page) }
                        .accessibilityActions { menu(page) }
                }
            }
            if rows.past > 0 {
                Button(rows.whole ? "Fewer" : "and \(rows.past) more") {
                    asked = true
                    whole.toggle()
                }
                .buttonStyle(.shellPlain)
                .font(ShellType.label)
                .padding(.leading, -ShellPlainButtonStyle.wordPad)
            }
        }
        .padding(.horizontal, NativeAgentSpacing.md)
        .padding(.bottom, NativeAgentSpacing.sm)
        .animation(Animation.respecting(NativeAgentMotion.glideCurve, reduceMotion: reduceMotion), value: rows)
    }

    private func stand(_ now: Drawn) {
        if stood.rows == now.rows || asked || !pointed {
            if stood.rows != now.rows { asked = false }
            stood = now
        } else {
            stood.lines.merge(now.lines) { _, new in new }
            for page in stood.rows.pages where now.lines[page] == nil { stood.lines[page]?.readable = false }
        }
        if HUDController.shared.replyShown != stood.rows.reply { HUDController.shared.replyShown = stood.rows.reply }
        clipped = clipped.filter { now.lines[$0.key] == $0.value }
        report(now.lines)
    }

    private func report(_ lines: [String: HUDWatched]) {
        let fitting = measured.filter { $0.value.whole && stood.rows.pages.contains($0.key) }
        HUDController.shared.hear(lines, drawn: fitting.mapValues(\.line))
    }

    private func drawn(_ pages: [String]) -> Drawn {
        var lines: [String: HUDWatched] = [:]
        for page in pages {
            lines[page] = appModel.face.slot(.page(page)).select("hud.line", as: PartFaceSnapshot.self) { HUDWatched($0) }
            if issues[page] != nil { lines[page]?.readable = false }
        }
        let resting = pages.filter { lines[$0]?.host == .card }
        let ranked = resting.enumerated().sorted {
            (rank(lines[$0.element], on: $0.element), $0.offset) < (rank(lines[$1.element], on: $1.element), $1.offset)
        }.map(\.element)
        return Drawn(lines: lines, rows: .init(reply: HUDController.shared.replyWaiting,
                                               pages: whole ? ranked : Array(ranked.prefix(Self.most)),
                                               past: max(ranked.count - Self.most, 0), whole: whole))
    }

    private func rank(_ watched: HUDWatched?, on page: String) -> Int {
        guard let watched, watched.readable else { return 4 }
        return switch watched.line.tone {
        case .failed: 0
        case .attention: 1
        case .done: clipped[page] == watched ? 3 : 2
        default: 4
        }
    }

    @ViewBuilder private func menu(_ page: String) -> some View {
        Button("Take out") {
            asked = true
            ViewTakeOut.take(page, levers: levers(page), appModel: appModel)
        }
        Button("Stop watching") {
            asked = true
            ViewTakeOut.putBack(page, levers: levers(page), appModel: appModel)
        }
    }

    private func levers(_ page: String) -> ViewLevers {
        ViewLevers(appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)?.levers ?? [])
    }
}

private struct HUDLineFit: Equatable, Sendable {
    let line: HUDWatched
    let whole: Bool

    struct Widths: PreferenceKey {
        static let defaultValue: [String: HUDLineFit] = [:]

        static func reduce(value: inout [String: HUDLineFit], nextValue: () -> [String: HUDLineFit]) {
            value.merge(nextValue()) { _, new in new }
        }
    }
}

private struct HUDLineRow: View {
    var page: String?
    var line: HUDWatched?
    let title: String
    let words: String
    let tone: PartFace.Tone
    let hint: String
    let act: () -> Void

    private var ink: ShellInk {
        switch tone {
        case .attention, .failed: .trouble
        case .done: .calm
        case .quiet: .quiet
        case .plain, .live: .text
        }
    }

    private var result: some View {
        Text(words.split(whereSeparator: \.isNewline).joined(separator: " "))
            .font(tone.turns ? ShellType.labelSemibold : ShellType.label)
            .monospacedDigit()
            .foregroundStyle(ink)
            .lineLimit(1)
    }

    var body: some View {
        Button(action: act) {
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                Text(title).foregroundStyle(ShellInk.quiet).lineLimit(1)
                    .frame(minWidth: NativeAgentShellLayout.controlHeight, alignment: .leading)
                Spacer(minLength: 0)
                result
                    .background {
                        if let page, let line, line.readable {
                            GeometryReader { offered in
                                result.fixedSize().hidden().background {
                                    GeometryReader { ideal in
                                        let fit = HUDLineFit(line: line, whole: ideal.size.width <= offered.size.width)
                                        Color.clear.preference(key: HUDLineFit.Widths.self, value: [page: fit])
                                    }
                                }
                            }
                        }
                    }
                    .layoutPriority(1)
            }
            .font(ShellType.label)
            .frame(minHeight: NativeAgentShellLayout.controlHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help([title, words].filter { !$0.isEmpty }.joined(separator: ": "))
        .accessibilityLabel([title, words].filter { !$0.isEmpty }.joined(separator: ". "))
        .accessibilityHint(hint)
    }
}
