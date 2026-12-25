import NativeAgentShared
import SwiftUI
// Blueprint: | `PhoneThingView.swift` | What is opened, whole, with its way back; a table or a view from the conversation drawn at a readable size, the table's rows shared as a real sheet |

struct PhoneThingView: View {
    let thing: PhoneThing

    var body: some View {
        NavigationStack {
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { PhoneRoom.shared.close(thing) } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .background { AliveRoom() }
        .macSyncErrorBanner()
        .tint(AlivePalette.text)
    }

    @ViewBuilder private var content: some View {
        switch thing.kind {
        case .made(let made, let preview, let shown): MadeThingView(thing: made, preview: preview, shown: shown).background { AliveRoom() }
        case .hit(let hit): PhoneSearchHit(hit: hit).background { AliveRoom() }
        case .sheet(let contents, let look, let origin): SheetThingView(contents: contents, look: look, origin: origin)
        case .drawing(let drawing, let message):
            ScrollView { TranscriptViewDrawing(drawing: drawing, message: message).padding(NativeAgentSpacing.lg) }
                .background { AliveRoom() }
                .navigationTitle(drawing.view.title)
                .navigationBarTitleDisplayMode(.inline)
        case .table(let ids): MobileTablePage(ids: ids)
        case .page(let page): page.view
        case .agent: AgentPage()
        case .settings(let connection): SettingsViewFull(opensConnection: connection)
        case .tool(let tool): tool.view
        }
    }
}

private struct SheetThingView: View {
    let contents: TranscriptTableContents
    let look: TableLook
    let origin: TranscriptTableOrigin
    @State private var file: URL?

    var body: some View {
        ScrollView {
            TranscriptTableView(contents: contents, look: look, origin: origin).padding(NativeAgentSpacing.lg)
        }
        .background { AliveRoom() }
        .navigationTitle(look.charted && contents.chart != nil ? "Chart" : "Table")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let file { ToolbarItem(placement: .primaryAction) { ShareLink(item: file) } }
        }
        .task {
            let rows = [contents.plainHeader] + contents.plainRows
            file = await Task.detached(priority: .utility) { Self.sheet(rows) }.value
        }
    }

    private nonisolated static func sheet(_ rows: [[String]]) -> URL? {
        let text = rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = folder.appending(path: "Table.csv")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file, options: .atomic)
            return file
        } catch { return nil }
    }

    private nonisolated static func field(_ text: String) -> String {
        guard text.contains(where: { ",\"\r\n".contains($0) || $0.isNewline }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
