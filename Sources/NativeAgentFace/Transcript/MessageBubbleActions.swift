import Foundation
import SwiftUI
import NativeAgentShared

// Blueprint: | `MessageBubbleActions.swift` | Bubble hover controls, "Ask about this" among them, and canonical message JSON sheet |

struct BubbleHoverBar: View {
    var message: TranscriptMessageReference
    var canRetry: Bool
    var onAsk: (() -> Void)?
    var onCopy: () -> Void
    var onRegenerate: () -> Void
    var isReading: Bool
    var onReadAloud: () -> Void
    var onStopReading: () -> Void

    private var isAssistant: Bool { message.role == "assistant" }

    var body: some View {
        HouseGlassContainer(spacing: 0) {
            HStack(spacing: NativeAgentSpacing.xs) {
                BubbleAction(icon: "doc.on.doc", help: "Copy message", action: onCopy)
                if let onAsk { BubbleAction(icon: "text.bubble", help: "Ask about this", action: onAsk) }

                if isAssistant && canRetry {
                    BubbleAction(icon: "arrow.clockwise", help: "Regenerate response", action: onRegenerate)
                }

                if isAssistant {
                    if isReading {
                        BubbleAction(icon: "speaker.slash", help: "Stop reading", action: onStopReading)
                    } else {
                        BubbleAction(icon: "speaker.wave.2", help: "Read aloud", action: onReadAloud)
                    }
                }
            }
            .padding(.horizontal, NativeAgentSpacing.sm)
            .padding(.vertical, NativeAgentSpacing.xs)
            .houseSurface(in: RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous))
        }
    }
}

private struct BubbleAction: View {
    var icon: String
    var help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(ShellType.glyph)
        }
        .buttonStyle(.shellGlyph)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct MessageJSONSheet: View {
    let message: TranscriptMessageReference
    @Environment(AppModel.self) private var appModel
    @SheetDismiss private var dismiss
    var body: some View {
        PageSheetHost(title: "Message data", onDone: { dismiss() }) {
            FaceDocumentReader(identity: [message.session, message.id], presentation: { _ in
                try await appModel.documentPresentation(.message(session: message.session, message: message.id))
            }).padding(NativeAgentSpacing.lg).scrollsInPlace()
        }
    }
}
