import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `SlashCommandMenu.swift` | The slash commands the leading word matches, the marked row kept in view |

struct SlashCommandMenu: View {
    @State private var hoveredCommand: String?
    let suggestions: SlashSuggestions
    let onSelect: (ChatSlashCommandDescriptor) -> Void

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(suggestions.commands) { cmd in
                    let selected = suggestions.marked == cmd.id
                    Button {
                        onSelect(cmd)
                    } label: {
                        HStack(spacing: NativeAgentSpacing.sm) {
                            Text(cmd.displayedInvocation)
                                .font(ShellType.mono)
                                .foregroundStyle(selected ? NativeAgentShell.room : NativeAgentShell.text)
                            Text(cmd.description)
                                .font(ShellType.caption)
                                .foregroundStyle(selected ? NativeAgentShell.room.opacity(0.8) : NativeAgentShell.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, NativeAgentSpacing.sm)
                        .padding(.vertical, NativeAgentSpacing.xs)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous)
                                    .fill(NativeAgentShell.text)
                            } else if hoveredCommand == cmd.id {
                                RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous)
                                    .fill(NativeAgentShell.quietFill)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(cmd.id)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .onHover { hoveredCommand = $0 ? cmd.id : (hoveredCommand == cmd.id ? nil : hoveredCommand) }
                }
            }
        }
        .frame(minWidth: NativeAgentShellLayout.menuWidth, maxHeight: NativeAgentShellLayout.menuMaxHeight)
        .padding(.vertical, NativeAgentSpacing.xs)
        .onChange(of: suggestions.marked, initial: true) { _, command in proxy.scrollTo(command) }
        }
    }
}
