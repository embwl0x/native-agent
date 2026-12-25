import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeCompare.swift` | `MadeCompare`: two versions of one piece held over each other at the same place and size, with a divider moved by hand, arrow keys or VoiceOver, the trackpad ticking at the middle: the one before to its left, the one that stands to its right; either that cannot be read says so |

struct MadeCompare: View {
    let before: FaceMakeVersion
    let now: FaceMakeVersion
    @Environment(AppModel.self) private var appModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var share = 0.5

    private static let reach: CGFloat = 28

    static func holds(_ version: FaceMakeVersion) -> Bool { !version.changesByHand && !version.isView }

    var body: some View {
        GeometryReader { room in
            let shape = now.shape, scale = min(room.size.width / shape.width, room.size.height / shape.height)
            let size = CGSize(width: shape.width * scale, height: shape.height * scale)
            ZStack {
                side(now, size)
                side(before, size).mask(alignment: .leading) { Rectangle().frame(width: size.width * share) }
                Rectangle().fill(.white).frame(width: 2).shadow(color: .black.opacity(0.4), radius: 2)
                    .overlay {
                        Image(systemName: "arrow.left.and.right").font(ShellType.glyph).foregroundStyle(.black)
                            .frame(width: Self.reach, height: Self.reach).background(.white, in: Circle()).shadow(color: .black.opacity(0.3), radius: 3)
                    }
                    .position(x: size.width * share, y: size.height / 2)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let next = min(1, max(0, value.location.x / size.width))
                if value.translation != .zero, (next < 0.5) != (share < 0.5) { NativeAgentTick.edge.play() }
                share = next
            })
            .pointerStyle(.columnResize)
            .overlay(alignment: .bottomLeading) { name(before).opacity(share > 0.12 ? 1 : 0) }
            .overlay(alignment: .bottomTrailing) { name(now).opacity(share < 0.88 ? 1 : 0) }
            .position(x: room.size.width / 2, y: room.size.height / 2)
        }
        .focusable()
        .onKeyPress(.leftArrow) { adjust(-1); return .handled }
        .onKeyPress(.rightArrow) { adjust(1); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Version \(before.version) over version \(now.version)")
        .accessibilityValue("\(Int(share * 100)) percent of version \(before.version)")
        .accessibilityAdjustableAction { adjust($0 == .increment ? 1 : -1) }
        .task(id: before.handle) { await read(before) }
        .task(id: now.handle) { await read(now) }
    }

    private func adjust(_ direction: Double) {
        share = min(1, max(0, (share * 10 + direction).rounded() / 10))
    }

    private func read(_ version: FaceMakeVersion) async {
        await MadePictures.of(version.handle).show(MadePictures.size(version, side: version.isPicture ? MadePictures.whole : 2048, dark: false),
                                                   MadePictures.read(version, client: appModel.client))
    }

    private func side(_ version: FaceMakeVersion, _ size: CGSize) -> some View {
        let standing = MadePictures.of(version.handle)
        return ZStack {
            Rectangle().fill(NativeAgentShell.quietFill)
            if let image = standing.image(dark: colorScheme == .dark) { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit) }
            else if let gone = standing.gone { Text(gone).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).padding() }
        }
        .frame(width: size.width, height: size.height)
    }

    private func name(_ version: FaceMakeVersion) -> some View {
        Text("Version \(version.version)").font(ShellType.caption).foregroundStyle(.white)
            .padding(.horizontal, NativeAgentSpacing.sm).padding(.vertical, NativeAgentSpacing.xs)
            .background(.black.opacity(0.5), in: Capsule())
            .padding(NativeAgentSpacing.sm)
            .allowsHitTesting(false)
    }
}
