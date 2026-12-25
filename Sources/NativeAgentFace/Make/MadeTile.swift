import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeTile.swift` | `MadeTile`: one made piece hung on a wall or in a strip: only its picture, the version before standing until the newest is read; the name, kind and length of the version on it, under the pointer, with keyboard focus and to VoiceOver; pressed it opens from its own place on the version it shows, and it is dragged, copied or asked about from there; and that picture by itself (`MadePicture`), which says so when it cannot be read |

struct MadeTile: View {
    let version: FaceMakeVersion
    let frame: CGRect
    let away: Bool
    let open: (String?) -> Void
    @Environment(AppModel.self) private var appModel
    @FocusState private var focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false
    @State private var stood: FaceMakeVersion?

    private var on: FaceMakeVersion { stood?.handle == version.handle ? version : stood ?? version }

    var body: some View {
        let on = self.on, appModel = self.appModel
        let look = { open(on.handle == version.handle ? nil : on.version) }
        MadePicture(version: version, size: frame.size, before: stood?.handle) { stood = version }
            .overlay(alignment: .bottomLeading) { words(on) }
            .clipShape(RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous).strokeBorder(NativeAgentShell.hairline, lineWidth: 0.5)
            }
            .overlay {
                FileGrip(picture: { MadePictures.of(on.handle).image() }, file: { await MadeHand.dragged(on, appModel) }, press: look)
            }
            .contentShape(Rectangle())
            .opacity(away ? 0 : 1)
            .pointerStyle(.link)
            .focusable(!away, interactions: .activate)
            .focused($focused)
            .onKeyPress(.space) { look(); return .handled }
            .onKeyPress(.return) { look(); return .handled }
            .onHover { hovering = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(on.title)
            .accessibilityValue(MadePictures.of(on.handle).gone ?? on.noun)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { look() }
            .modifier(MadeMenu(version: on, open: look))
            .accessibilityHidden(away)
    }

    private func words(_ version: FaceMakeVersion) -> some View {
        let named = hovering || focused
        return ZStack(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 0) {
                Text(version.title).font(ShellType.labelMedium).lineLimit(2)
                Text(version.noun.capitalized).font(ShellType.caption).opacity(0.8)
            }
            .foregroundStyle(.white)
            .padding(NativeAgentSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if contrast == .increased { Color.black }
                else { LinearGradient(colors: [.black.opacity(0.72), .black.opacity(0)], startPoint: .bottom, endPoint: .top) }
            }
            .opacity(named ? 1 : 0)
            if let seconds = version.seconds {
                Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                    .font(ShellType.caption).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, NativeAgentSpacing.xs).padding(.vertical, NativeAgentSpacing.hair)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(NativeAgentSpacing.xs)
                    .opacity(named ? 0 : 1)
            }
        }
        .animation(NativeAgentMotion.quick, value: named)
    }
}

struct MadePicture: View {
    private struct Ask: Equatable {
        let handle: String
        let size: StandingPicture.Size
    }

    let version: FaceMakeVersion
    let size: CGSize
    var before: String?
    var stands: () -> Void = {}
    @Environment(AppModel.self) private var appModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead

    var body: some View {
        let dark = colorScheme == .dark, own = MadePictures.of(version.handle)
        let ask = Ask(handle: version.handle, size: MadePictures.size(version, side: MadePictures.side(for: size), dark: dark))
        let standing = own.image(dark: dark)
        let settled = (own.current && standing != nil) || own.gone != nil
        ZStack {
            Rectangle().fill(NativeAgentShell.quietFill)
            if let image = settled ? standing : before.flatMap({ MadePictures.of($0).image(dark: dark) }) ?? standing {
                Image(nsImage: image).resizable().interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .clipped()
                    .id(ObjectIdentifier(image))
                    .transition(NativeAgentMotion.fadeIn)
            } else if let gone = own.gone {
                Text(size.width > 90 ? gone : "No picture").font(ShellType.caption).foregroundStyle(ShellInk.quiet).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8).padding(size.width > 90 ? NativeAgentSpacing.sm : NativeAgentSpacing.hair)
            }
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: settled ? version.handle : nil, initial: true) { _, now in if now != nil { stands() } }
        .task(id: ask) {
            guard !quietOffscreenRead else { return }
            await MadePictures.of(version.handle).show(ask.size, MadePictures.read(version, client: appModel.client))
        }
    }
}
