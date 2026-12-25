import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SimpleThreadPresentation.swift` | Thread typography, line formatting and local geometry |

extension View {
    func simpleRoomColumn(gutter: CGFloat = NativeAgentShellLayout.roomGutter) -> some View {
        padding(.horizontal, gutter)
            .frame(maxWidth: NativeAgentShellLayout.roomColumn, alignment: .topLeading)
            .padding(.leading, NativeAgentShellLayout.roomLeadingInset)
            .padding(.trailing, NativeAgentShellLayout.roomTrailingInset)
            .frame(maxWidth: .infinity, alignment: NativeAgentShellLayout.roomAlignment)
    }
}

struct SimpleThreadHeader<Mark: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let mark: () -> Mark

    var body: some View {
        HStack(spacing: NativeAgentSpacing.md) {
            mark()
            VStack(alignment: .leading, spacing: NativeAgentSpacing.hair) {
                Text(title)
                    .font(ShellType.title)
                    .foregroundStyle(ShellInk.text)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(ShellType.label)
                    .foregroundStyle(ShellInk.quiet)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .simpleRoomColumn()
        .padding(.top, NativeAgentSpacing.lg)
        .padding(.bottom, NativeAgentSpacing.md)
        .accessibilityElement(children: .combine)
    }
}

struct SimpleThreadLine<Mark: View, Trailing: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let mark: () -> Mark
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            mark()
            HStack(spacing: NativeAgentSpacing.sm) {
                Text(title)
                    .font(ShellType.labelSemibold)
                    .foregroundStyle(ShellInk.quiet)
                    .accessibilityAddTraits(.isHeader)
                    .layoutPriority(1)
                if let subtitle {
                    Text(subtitle)
                        .font(ShellType.label)
                        .foregroundStyle(ShellInk.quiet)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            trailing()
        }
    }
}

struct SimpleTranscriptEntry: View, Equatable {
    let speaker: String
    let text: String
    let at: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            HStack(spacing: NativeAgentSpacing.sm) {
                Text(speaker)
                    .font(ShellType.labelSemibold)
                    .foregroundStyle(ShellInk.text)
                if let at {
                    Text(at.formatted(date: .abbreviated, time: .shortened))
                        .font(ShellType.caption)
                        .foregroundStyle(ShellInk.quiet)
                }
            }
            SimpleLiveText(text: text)
                .transcriptFont()
                .foregroundStyle(ShellInk.text)
                .lineSpacing(NativeAgentShellLayout.replyLineSpacing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: NativeAgentShellLayout.replyMaxWidth, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SimpleLiveText: View {
    let text: String
    @State private var rendered: AttributedString?

    var body: some View {
        Group {
            if let rendered {
                Text(rendered)
            } else {
                Text("Formatting message…")
            }
        }
        .task(id: text) {
            let parsed = await Task.detached(priority: .userInitiated) { [text] in
                ChatRichContentParser.inline(text).presentation
            }.value
            guard !Task.isCancelled else { return }
            rendered = parsed
        }
    }
}
