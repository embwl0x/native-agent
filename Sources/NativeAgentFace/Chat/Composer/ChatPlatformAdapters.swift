import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatPlatformAdapters.swift` | Chat platform adapters: attachment drops with mounted-page visibility |

struct ChatAttachmentDropTarget: ViewModifier {
    var isEnabled = true
    var contentTypes = ChatAttachmentTypeResolver.attachmentTypeIdentifiers
    var onDrop: ([NSItemProvider]) -> Bool
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onDrop(
                of: isEnabled ? contentTypes : [],
                isTargeted: $isTargeted
            ) { providers in
                guard isEnabled else { return false }
                return onDrop(providers)
            }
            .overlay {
                if isEnabled && isTargeted {
                    RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous)
                        .fill(NativeAgentShell.softFill)
                        .overlay {
                            RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous)
                                .strokeBorder(NativeAgentShell.tertiary, lineWidth: 1)
                        }
                        .padding(NativeAgentSpacing.xs)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transaction { $0.animation = nil }
                }
            }
    }
}
