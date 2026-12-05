import SwiftUI
import WidgetKit
// Blueprint: | `NativeAgentStatusWidget.swift` | Mac status widget configuration |

@main
@available(macOS 27, *)
struct NativeAgentStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: NativeAgentWidgetSnapshot.kind, provider: StatusProvider()) { entry in
            StatusView(entry: entry)
        }
        .configurationDisplayName("Agent status")
        .description("What the agent is doing and what's waiting on you.")
        .supportedFamilies([.systemSmall])
    }
}
