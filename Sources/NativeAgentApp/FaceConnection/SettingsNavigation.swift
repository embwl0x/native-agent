import BodyRuntime
import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SettingsNavigation.swift` | Body navigation requests opening the renderer's canonical Settings pages |

@MainActor
enum SettingsLink {
    static func open(_ item: SidebarItem, tab: String? = nil) {
        var destination = NativeAgentNavigationDestination.sidebar(item).faceDestination
        destination?.item = tab
        AppDelegate.requestFaceWindowIfInstalled(destination: destination)
    }
}
