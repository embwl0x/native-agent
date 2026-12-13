import SwiftUI
// Blueprint: | `MainWindowContent.swift` | Renderer main-window content and opening |

struct MainWindowContent: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView()
            .macFaceStyle()
            .background { ShellWindowChrome() }
            .onAppear {
                ApplicationLifetime.shared.configureMainWindowOpening { [openWindow] in
                    openWindow(id: ApplicationLifetime.mainSceneID)
                }
            }
    }
}
