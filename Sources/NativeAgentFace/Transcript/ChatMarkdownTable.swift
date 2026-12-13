import NativeAgentShared
import SwiftUI

// Blueprint: | `ChatMarkdownTable.swift` | `ChatMarkdownTableView`: a parsed transcript table (`ChatMarkdownTable`, NativeAgentShared) as a Grid |

struct ChatMarkdownTableView: View {
    let table: ChatMarkdownTable
    let cells: [[AttributedString]]

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: NativeAgentSpacing.sm, verticalSpacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { row, values in
                GridRow {
                    ForEach(Array(values.enumerated()), id: \.offset) { column, value in
                        cellText(value, column: column)
                            .transcriptFont(row == 0 ? ShellType.captionSize : ShellType.bodySize, weight: row == 0 ? .medium : .regular)
                            .foregroundStyle(row == 0 ? NativeAgentShell.secondary : NativeAgentShell.text)
                            .textCase(row == 0 ? .uppercase : nil)
                            .padding(.vertical, NativeAgentSpacing.xs)
                    }
                }
                if row < cells.count - 1 {
                    Divider().opacity(row == 0 ? 0.4 : 0.15).gridCellUnsizedAxes(.horizontal)
                }
            }
        }
        .padding(.horizontal, NativeAgentSpacing.sm)
        .padding(.vertical, NativeAgentSpacing.xs)
        .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func cellText(_ text: AttributedString, column: Int) -> some View {
        let align = table.align(column)
        let aligned: Alignment = switch align {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
        let textAligned: TextAlignment = switch align {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
        Text(text)
        .multilineTextAlignment(textAligned)
        .frame(maxWidth: .infinity, alignment: aligned)
        .gridColumnAlignment(aligned.horizontal)
    }
}
