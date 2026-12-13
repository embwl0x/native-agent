import SwiftUI
import AppKit
import NativeAgentShared

// Blueprint: | `PageSheetHost.swift` | Shared page sheet framing and the focused Desk research sheet |

enum DeskPageSheet: String, Identifiable {
    case research

    var id: String { rawValue }
}

struct DeskPageSheetHost: View {
    let sheet: DeskPageSheet
    let onDone: () -> Void

    private var title: String {
        switch sheet {
        case .research: "Look something up"
        }
    }

    var body: some View {
        PageSheetHost(title: title, onDone: onDone) {
            switch sheet {
            case .research: ResearchView()
            }
        }
    }
}

struct PageSheetHost<Content: View>: View {
    let title: String?
    var size: ShellSheetSize = .page
    let onDone: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShellSheetHeader(title: title, onDone: onDone)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .shellSheetFrame(size)
    }
}
