import BodyRuntime
import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SettingsNavigation.swift` | Body navigation requests opening the renderer's canonical Settings pages |

@MainActor
enum SettingsLink {
    static func open(_ item: SidebarItem, tab: String? = nil) {
        guard let page = SidebarItem.doorPage(item) else { return }
        let destination = FaceDestination(page: page, item: tab ?? SidebarItem.shellHome(for: item)?.tab, session: nil, message: nil)
        AppDelegate.requestFaceWindowIfInstalled(destination: destination)
    }
}
