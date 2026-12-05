import Foundation
import NativeAgentShared
import SwiftUI
import WidgetKit
// Blueprint: | `StatusView.swift` | Widget status, waiting count and update time |

@available(macOS 27, *)
struct StatusView: View {
    let entry: StatusEntry

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Label(entry.snapshot?.name ?? "NativeAgent", systemImage: "sparkle")
                .font(NativeAgentFont.section)
                .foregroundStyle(NativeAgentBrand.accentDeep)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(entry.status)
                .font(NativeAgentFont.body)
                .lineLimit(nil)
            if let count = entry.snapshot?.waitingCount {
                Text("\(count) waiting on you")
                    .font(NativeAgentFont.label)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let date = entry.snapshot?.updatedAt {
                Text("Updated \(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(NativeAgentFont.tag)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(.thinMaterial, for: .widget)
        .privacySensitive()
    }
}
