import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `SlashCommandMenu.swift` | Filtered selection from the shared slash command registry |

struct SlashCommandMenu: View {
    @State private var hoveredCommand: String?
    var filter: String
    var selectedCommand: String?
    var onSelect: (String) -> Void
    var onDismiss: (() -> Void)? = nil

    static func commands(filter: String) -> [ChatSlashCommandDescriptor] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ChatSlashCommandRegistry.all.filter { query.isEmpty || $0.command.hasPrefix(query) }
    }

    private var filtered: [ChatSlashCommandDescriptor] { Self.commands(filter: filter) }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(filtered) { cmd in
                    Button {
                        onSelect(cmd.selection)
                    } label: {
                        HStack(spacing: NativeAgentSpacing.sm) {
                            Text(cmd.displayedInvocation)
                                .font(ShellType.mono)
                                .foregroundStyle(NativeAgentShell.text)
                            Text(cmd.description)
                                .font(ShellType.caption)
                                .foregroundStyle(NativeAgentShell.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, NativeAgentSpacing.sm)
                        .padding(.vertical, NativeAgentSpacing.xs)
                        .background {
                            if hoveredCommand == cmd.id || selectedCommand == cmd.id {
                                RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous)
                                    .fill(NativeAgentShell.softFill)
                            }
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous)
                                .strokeBorder(NativeAgentShell.text, lineWidth: selectedCommand == cmd.id ? 2 : 0)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(cmd.id)
                    .accessibilityAddTraits(selectedCommand == cmd.id ? [.isSelected] : [])
                    .onHover { hoveredCommand = $0 ? cmd.id : (hoveredCommand == cmd.id ? nil : hoveredCommand) }
                }
            }
        }
        .frame(minWidth: 320, maxHeight: 280)
        .padding(.vertical, NativeAgentSpacing.xs)
        .onChange(of: selectedCommand, initial: true) { _, command in
            if let command { proxy.scrollTo(command) }
        }
        .background(
            Button("") { onDismiss?() }
                .keyboardShortcut(.escape, modifiers: [])
                .hidden()
        )
        }
    }
}
