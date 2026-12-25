import SwiftUI
import WidgetKit
// Blueprint: | `NativeAgentActivityWidgets.swift` | The Live Activities this app shows: an open voice line and nothing else |

@main
struct NativeAgentActivityWidgets: WidgetBundle {
    var body: some Widget { PhoneVoiceWidget() }
}
