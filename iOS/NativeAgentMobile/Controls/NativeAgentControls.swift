import SwiftUI
import WidgetKit
// Blueprint: | `NativeAgentControls.swift` | What the user can place on the phone's own surfaces: the glance as a widget and the voice press as a control |

@main
struct NativeAgentControls: WidgetBundle {
    var body: some Widget {
        PhoneGlanceWidget()
        VoicePressControl()
    }
}

struct VoicePressControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "NativeAgentMobile.QuickAsk") {
            ControlWidgetButton(action: VoicePressIntent()) {
                Label("Talk", systemImage: "waveform")
            }
        }
        .displayName("Talk to Your Agent")
        .description("Speak, press again, and hear the answer.")
    }
}
