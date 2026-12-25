import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeStrip.swift` | `MadeStrip`: a page's one row of the newest made pieces, as many as fit, drawn for a `made` leaf; its last place says how many more there are and opens the wall over that page; a piece pressed grows out of the row into the page's own room (`MadePageRoom`), or opens where Make is shown when the page has none; nothing made draws nothing |

struct MadeStrip: View {
    @Environment(AppModel.self) private var appModel
    @Environment(MadeStage.self) private var stage: MadeStage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reading = MadeReading()

    var body: some View {
        let pieces = appModel.face.slot(.makeShelf).select("pieces", as: MakeShelfFace.self) { $0?.pieces ?? [] }
        VStack(spacing: 0) {
            if !pieces.isEmpty {
                GeometryReader { proxy in
                    let layout = reading.strip(pieces, width: proxy.size.width)
                    ZStack(alignment: .topLeading) {
                        ForEach(layout.tiles) { tile in
                            MadeTile(version: tile.version, frame: tile.frame, away: stage.map { $0.piece == tile.id && $0.flies } ?? false) { open(tile.id, version: $0) }
                                .offset(x: tile.frame.minX, y: tile.frame.minY)
                                .transition(reading.arrived.contains(tile.id) ? NativeAgentMotion.pop(reduceMotion: reduceMotion) : .opacity)
                        }
                        if let more = layout.more { rest(pieces.count - layout.tiles.count, in: more) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: pieces.map(\.reference))
                    .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(MadeStage.room)).origin } action: { reading.origin = $0 }
                }
                .frame(height: MadeLayout.stripHeight)
                .onAppear(perform: hang)
                .onDisappear { stage?.hangs[.strip] = nil }
            }
        }
        .modifier(FaceObservation(demand: .key(.makeShelf)))
    }

    private func rest(_ count: Int, in frame: CGRect) -> some View {
        Button {
            if let stage { stage.showWall(true) } else { MadeHand.show(nil, version: nil, appModel) }
        } label: {
            Text("\(count) more").font(ShellType.labelMedium)
                .frame(width: frame.width, height: frame.height)
                .background(NativeAgentShell.quietFill, in: RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: frame.minX, y: frame.minY)
        .help("See everything I've made")
    }

    private func open(_ reference: String, version: String?) {
        if let stage { stage.press(reference, version: version) } else { MadeHand.show(reference, version: version, appModel) }
    }

    private func hang() {
        let reading = reading
        stage?.hangs[.strip] = { reference, _ in
            reading.place(of: reference)
        }
    }
}

struct MadePageRoom: ViewModifier {
    let page: String
    let top: CGFloat
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @State private var piece: String?

    func body(content: Content) -> some View {
        let title = appModel.face.slot(.makeShelf).select("title:" + (piece ?? ""), as: MakeShelfFace.self) { shelf in
            shelf?.pieces.first { $0.reference == piece }?.title
        }
        MadeRoom(piece: piece, top: top, choose: { piece = $0 }) { MadePageWall(page: content, top: top) }
            .transformPreference(AskBarOpening.self) { values in
                if let piece { values[page] = .init(link: PageFaceKey.madeLink(piece), title: title ?? "") }
            }
            .onChange(of: WorkPaneState.shared.askedOnDesk, initial: true) { _, asked in
                guard page == "desk", let asked, !quietOffscreenRead else { return }
                WorkPaneState.shared.askedOnDesk = nil
                if piece == asked { MadeFlight.waiting = nil }
                piece = asked
            }
    }
}

private struct MadePageWall<Page: View>: View {
    let page: Page
    let top: CGFloat
    @Environment(AppModel.self) private var appModel
    @Environment(MadeStage.self) private var stage

    var body: some View {
        ZStack(alignment: .topLeading) {
            page
                .opacity(stage.wallOpen ? 0 : 1)
                .allowsHitTesting(!stage.wallOpen)
                .accessibilityHidden(stage.wallOpen)
            if stage.wallOpen {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                    HStack(spacing: NativeAgentSpacing.sm) {
                        Button("Back") { stage.back() }.buttonStyle(.shellPlain)
                        Text("What I made").font(ShellType.labelSemibold)
                    }
                    .font(ShellType.label)
                    .padding(.horizontal, WorkPane.inset.leading)
                    MadeWall(pieces: appModel.face.slot(.makeShelf).select("pieces", as: MakeShelfFace.self) { $0?.pieces ?? [] })
                }
                .padding(.top, top + WorkPane.inset.top)
                .transition(NativeAgentMotion.reveal())
            }
        }
    }
}
