import SwiftUI
import NativeAgentShared
// Blueprint: | `AliveNotice.swift` | The phone's one notice: a quiet glass plate pinned under a header or in the flow (words in the text and secondary inks, the trouble ink only on its glyph when it needs attention, never a painted strip; pinned, its words are height-bounded and scroll inside it), its worded actions wrapping under the words, dismissal and "more" fold; the notice lane that shows one of several (newest or most actionable first) and folds the rest; the Mac sync notice drawn on it, and `macSyncErrorBanner()`, which holds one dismissal for a whole stack whose pages pin that notice under their header |

enum AliveNoticeTone { case quiet, attention }

struct AliveNotice: View {
    let message: String
    var systemImage = "info.circle"
    var tone: AliveNoticeTone = .quiet
    var action: (title: String, handler: () -> Void)? = nil
    var dismissLabel: String? = nil
    var onDismiss: (() -> Void)? = nil
    var moreCount = 0
    var onMore: (() -> Void)? = nil
    var bounded = true

    private static let wordsLimit: CGFloat = 168

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            HStack(alignment: .top, spacing: NativeAgentSpacing.sm) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tone == .attention ? AlivePalette.trouble : AlivePalette.secondary)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                if bounded {
                    AliveCappedHeight(limit: Self.wordsLimit) {
                        ScrollView { words }
                            .scrollBounceBehavior(.basedOnSize)
                    }
                } else {
                    words
                }
                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AlivePalette.secondary)
                            .frame(width: AliveMetrics.titleRow, height: AliveMetrics.titleRow)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -NativeAgentSpacing.md)
                    .accessibilityLabel(dismissLabel ?? "Dismiss")
                }
            }
            if action != nil || (moreCount > 0 && onMore != nil) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: NativeAgentSpacing.lg) {
                        actionButton
                        Spacer(minLength: 0)
                        moreButton
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        actionButton
                        moreButton
                    }
                }
                .padding(.leading, AliveMetrics.dot + NativeAgentSpacing.sm + NativeAgentSpacing.xs)
                .padding(.vertical, -NativeAgentSpacing.sm)
            }
        }
        .padding(.horizontal, NativeAgentSpacing.md + NativeAgentSpacing.xs)
        .padding(.vertical, NativeAgentSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .aliveGlass(in: RoundedRectangle(cornerRadius: NativeAgentRadius.plate, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var words: some View {
        let words = AliveNoticeWords(message)
        return VStack(alignment: .leading, spacing: 2) {
            Text(words.headline)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AlivePalette.text)
            if let detail = words.detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(AlivePalette.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var actionButton: some View {
        if let action {
            AliveNoteAction(title: action.title, action: action.handler)
        }
    }

    @ViewBuilder private var moreButton: some View {
        if moreCount > 0, let onMore {
            Button(action: onMore) {
                Text(AliveWords.count(moreCount, "more notice"))
                    .font(.footnote)
                    .foregroundStyle(AlivePalette.secondary)
                    .frame(minHeight: AliveMetrics.titleRow)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the next notice")
        }
    }
}

private struct AliveCappedHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let first = subviews.first else { return .zero }
        let natural = first.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? natural.width, height: min(natural.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

struct AliveNoticeWords {
    let headline: String
    let detail: String?

    init(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = trimmed.range(of: ". ")
        guard let end = sentence ?? trimmed.range(of: "\n") else {
            headline = trimmed
            detail = nil
            return
        }
        let rest = trimmed[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        headline = String(trimmed[..<end.lowerBound]) + (sentence == nil ? "" : ".")
        detail = rest.isEmpty ? nil : rest
    }
}

struct AliveNoticeItem: Identifiable {
    let id: String
    let message: String
    let systemImage: String
    var tone: AliveNoticeTone = .attention
    var dismissLabel: String? = nil
    var action: (title: String, handler: () -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    var key: String { id + "\u{1F}" + message }
}

struct AliveNoticeLane: View {
    let items: [AliveNoticeItem]
    var newestFirst = true
    var bounded = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var order: [String] = []

    private var shown: AliveNoticeItem? {
        newestFirst ? items.first { $0.key == order.last } ?? items.last
            : items.first { $0.key == order.first } ?? items.first
    }

    var body: some View {
        ZStack(alignment: .top) {
            if let shown {
                AliveNotice(message: shown.message, systemImage: shown.systemImage, tone: shown.tone,
                            action: shown.action, dismissLabel: shown.dismissLabel, onDismiss: shown.onDismiss,
                            moreCount: items.count - 1, onMore: { setAside(shown.key) }, bounded: bounded)
                    .id(shown.key)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: shown?.key)
        .onChange(of: items.map(\.key), initial: true) { _, keys in
            order = newestFirst ? order.filter(keys.contains) + keys.filter { !order.contains($0) } : keys
        }
    }

    private func setAside(_ key: String) {
        order.removeAll { $0 == key }
        if newestFirst { order.insert(key, at: 0) } else { order.append(key) }
    }
}

@MainActor
@Observable
final class AliveSyncNoticeHold {
    var dismissed: String?

    var visibleMessage: String? {
        MacSyncErrorBannerPresentation.visibleMessage(syncError: iCloudSyncEngine.shared.syncError, dismissedMessage: dismissed)
    }
}

private struct AliveSyncNoticeKey: EnvironmentKey { static let defaultValue: AliveSyncNoticeHold? = nil }
extension EnvironmentValues {
    var aliveSyncNotice: AliveSyncNoticeHold? {
        get { self[AliveSyncNoticeKey.self] }
        set { self[AliveSyncNoticeKey.self] = newValue }
    }
}

struct MacSyncErrorBanner: View {
    let hold: AliveSyncNoticeHold
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsConnection = false

    var body: some View {
        let message = hold.visibleMessage
        Group {
            if let message {
                AliveNotice(message: message, systemImage: "exclamationmark.icloud", tone: .attention,
                            action: ("Connection", { showsConnection = true }),
                            dismissLabel: "Dismiss sync notice", onDismiss: { hold.dismissed = message })
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: message)
        .sheet(isPresented: $showsConnection) {
            NavigationStack { SettingsViewFull(presentation: .sheet, opensConnection: true) }
                .macSyncErrorBanner()
        }
    }
}

enum MacSyncErrorBannerPresentation {
    static func visibleMessage(syncError: String?, dismissedMessage: String?) -> String? {
        guard let message = syncError.trimmedNonEmpty, message != dismissedMessage else {
            return nil
        }
        return message
    }
}

private struct MacSyncNoticeCarrier: ViewModifier {
    @State private var hold = AliveSyncNoticeHold()

    func body(content: Content) -> some View {
        content
            .environment(\.aliveSyncNotice, hold)
            .onChange(of: iCloudSyncEngine.shared.syncError) { _, newValue in
                if newValue.trimmedNonEmpty == nil { hold.dismissed = nil }
            }
    }
}

extension View {
    func macSyncErrorBanner() -> some View {
        modifier(MacSyncNoticeCarrier())
    }
}
