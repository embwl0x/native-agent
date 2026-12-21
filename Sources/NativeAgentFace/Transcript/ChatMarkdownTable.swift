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
                            .monospacedDigit()
                            .transcriptFont(ShellType.bodySize, weight: row == 0 ? .semibold : .regular)
                            .foregroundStyle(ShellInk.text)
                            .padding(.vertical, NativeAgentSpacing.xs)
                    }
                }
                if row < cells.count - 1 {
                    Divider().opacity(row == 0 ? 1 : 0.5).gridCellUnsizedAxes(.horizontal)
                }
            }
        }
        .padding(.horizontal, NativeAgentSpacing.sm)
        .padding(.vertical, NativeAgentSpacing.xs)
        .quietCard(in: RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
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
