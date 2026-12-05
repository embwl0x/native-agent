import SwiftUI
// Blueprint: | `MenuBarOpenButton.swift` | Body menu-bar action that opens the main window |

struct MenuBarOpenButton: View {
    var body: some View {
        Button("Open NativeAgent", systemImage: "macwindow") {
            AppDelegate.requestFaceWindowIfInstalled()
        }
    }
}
