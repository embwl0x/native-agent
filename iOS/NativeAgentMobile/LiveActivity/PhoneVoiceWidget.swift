import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit
// Blueprint: | `PhoneVoiceWidget.swift` | An open voice line on the Lock Screen and in the Dynamic Island: what it is doing, how long the microphone has been open and the key for this take, never the words |

struct PhoneVoiceWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PhoneVoiceAttributes.self) { context in
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.attributes.agentName).font(.headline)
                    status(context)
                }
                Spacer()
                timer(context)
                endKey(context)
            }
            .padding()
            .widgetURL(PhoneGlance.voiceLink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text(context.attributes.agentName).font(.headline) }
                DynamicIslandExpandedRegion(.trailing) { timer(context) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        status(context)
                        Spacer()
                        endKey(context)
                    }
                }
            } compactLeading: {
                Image(systemName: glyph(context))
            } compactTrailing: {
                timer(context).frame(maxWidth: 48)
            } minimal: {
                Image(systemName: glyph(context))
            }
            .widgetURL(PhoneGlance.voiceLink)
        }
    }

    private func glyph(_ context: ActivityViewContext<PhoneVoiceAttributes>) -> String {
        if context.isStale || context.state.take == nil { return "questionmark" }
        if context.state.paused == true { return "pause.fill" }
        if context.state.liveSince != nil { return "mic.fill" }
        return context.state.operation == .finish ? "hourglass" : "waveform"
    }

    private func status(_ context: ActivityViewContext<PhoneVoiceAttributes>) -> some View {
        Text(context.isStale || context.state.take == nil ? "Open NativeAgent to check" : context.state.status)
            .font(.caption)
            .lineLimit(2)
    }

    @ViewBuilder private func timer(_ context: ActivityViewContext<PhoneVoiceAttributes>) -> some View {
        if let liveSince = context.state.liveSince, !context.isStale {
            Text(liveSince, style: .timer).monospacedDigit().multilineTextAlignment(.trailing)
        }
    }

    @ViewBuilder private func endKey(_ context: ActivityViewContext<PhoneVoiceAttributes>) -> some View {
        if let take = context.state.take, let operation = context.state.operation {
            Button(intent: VoiceEndIntent(line: context.attributes.line, take: take, operation: operation)) {
                if context.state.paused == true { Text("Off").frame(minWidth: 44, minHeight: 44) }
                else { Image(systemName: operation == .finish ? "stop.fill" : "speaker.slash.fill").frame(width: 44, height: 44) }
            }
            .accessibilityLabel(operation.label)
        }
    }
}
