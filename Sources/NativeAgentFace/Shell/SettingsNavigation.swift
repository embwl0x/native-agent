import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SettingsNavigation.swift` | SettingsLink routes to canonical pages; ShellPageFrame supplies shared page layout |

@MainActor
enum SettingsLink {
    static func open(_ item: SidebarItem, tab: String? = nil) {
        guard let appModel = ApplicationLifetime.shared.appModel else { return }
        appModel.enqueueWindowAction(.settings(item, tab: tab))
    }

    static func route(_ item: SidebarItem, tab: String?) throws {
        try Task.checkCancellation()
        ApplicationLifetime.shared.request(.sidebar(item, tab: tab))
    }
}

struct ShellPageFrame<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AlivePageHeader(title: title, line: subtitle, lineID: "shell.page.subtitle")
                .padding(.horizontal, NativeAgentSpacing.pageInset)
                .padding(.top, TodayMetrics.topPadding)
                .frame(maxWidth: TodayMetrics.contentWidth, alignment: .leading)
                .frame(maxWidth: .infinity)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .aliveTopDissolve()
                .pageScrollColumn()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .scrollContentBackground(.hidden)
        .tint(NativeAgentShell.text)
        .navigationTitle(title)
        .navigationBarBackButtonHidden(true)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}
