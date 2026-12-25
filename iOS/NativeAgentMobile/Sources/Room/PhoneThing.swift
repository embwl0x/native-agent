import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `PhoneThing.swift` | Anything that opens whole on the phone: a made thing, a table or a view from the conversation, the table, a page, the agent, Settings or one of the kept tools; what it is called and which of the Mac's readings it draws from |

enum PhoneTool: String, CaseIterable, Identifiable {
    case graph, turns, tools, diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .graph: "Knowledge Graph"
        case .turns: "Turn Inspector"
        case .tools: "Mac Tools"
        case .diagnostics: "Diagnostics"
        }
    }

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .graph: KnowledgeGraphView()
        case .turns: TurnInspectorView()
        case .tools: MacToolsView()
        case .diagnostics: DiagnosticsView()
        }
    }
}

struct PhoneThing: Identifiable {
    enum Kind {
        case made(MadeThing, ChatAttachmentSummary?, shown: UIImage?)
        case hit(ShelfHit)
        case sheet(TranscriptTableContents, TableLook, TranscriptTableOrigin)
        case drawing(ViewDrawing, String)
        case table([String]?)
        case page(MobileFaceDestination)
        case agent
        case settings(connection: Bool)
        case tool(PhoneTool)
    }

    let id = UUID()
    let kind: Kind

    init(_ kind: Kind) { self.kind = kind }

    static func made(_ piece: TranscriptPiece, in conversation: String) -> PhoneThing {
        PhoneThing(.made(MadeThing(conversation: conversation, message: piece.message, attachment: piece.attachment),
                         piece.attachment, shown: piece.picture))
    }

    var group: NAMobileSnapshotGroup? {
        switch kind {
        case .made, .hit, .sheet, .drawing: nil
        case .table: .desk
        case .page(let page): ["today", "inbox"].contains(page.page) ? .activity : page.page == "desk" ? .desk : .advanced
        case .agent, .settings, .tool: .advanced
        }
    }

    var pushed: MobileFaceDestination? {
        switch kind {
        case .page(let page): page
        case .table(let ids): .table(ids)
        default: nil
        }
    }

    func isSame(as other: PhoneThing) -> Bool {
        switch (kind, other.kind) {
        case (.made(let one, _, _), .made(let two, _, _)): one.subject == two.subject && one.returning == two.returning
        case (.hit(let one), .hit(let two)): one.id == two.id && one.line.seal == two.line.seal
        case (.table(let one), .table(let two)): one == two
        case (.page(let one), .page(let two)): one == two
        case (.sheet(let one, let look, let from), .sheet(let two, let other, let source)): one == two && look === other && from == source
        case (.drawing(let one, let a), .drawing(let two, let b)): one == two && a == b
        case (.settings(let one), .settings(let two)): one == two
        case (.agent, .agent): true
        case (.tool(let one), .tool(let two)): one == two
        default: false
        }
    }
}
