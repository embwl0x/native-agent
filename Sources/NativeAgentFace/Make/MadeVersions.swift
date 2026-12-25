import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeVersions.swift` | `MadeVersions`: a piece's versions as small pictures in one row that scrolls, the oldest first, each wide enough to press and only the near ones there at all, with the tries never shown as smaller marks between them in the order they were made, and a dot on each the user said something of; one is pressed, or the pointer drawn along the row, to turn the open piece to it, the trackpad ticking at each one crossed, and the one open is kept in sight |

struct MadeVersions: View {
    let versions: [FaceMakeVersion]
    let tries: Set<String>
    let chosen: String?
    let choose: (FaceMakeVersion) -> Void
    let press: (FaceMakeVersion) -> Void

    private static let size = CGSize(width: 52, height: 40)
    private static let mark = CGSize(width: 26, height: 20)
    private static let gap = NativeAgentSpacing.xs

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: Self.gap) {
                    ForEach(versions, id: \.version) { version in tile(version, here: version.version == chosen) }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    guard let version = version(at: value.location.x), version.version != chosen else { return }
                    if value.translation != .zero { NativeAgentTick.edge.play() }
                    choose(version)
                }.onEnded { value in
                    if value.translation == .zero, let version = version(at: value.location.x) { press(version) }
                })
            }
            .scrollIndicators(.never)
            .onAppear { if let chosen { reader.scrollTo(chosen, anchor: .center) } }
            .onChange(of: chosen) { _, now in if let now { reader.scrollTo(now) } }
        }
        .frame(height: Self.size.height)
        .help("Press a version, or drag along them")
    }

    private func size(_ version: FaceMakeVersion) -> CGSize { tries.contains(version.version) ? Self.mark : Self.size }

    private func version(at x: CGFloat) -> FaceMakeVersion? {
        var edge: CGFloat = 0
        return versions.first { version in
            edge += size(version).width + Self.gap
            return x < edge
        } ?? versions.last
    }

    private func tile(_ version: FaceMakeVersion, here: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous), isTry = tries.contains(version.version)
        return MadePicture(version: version, size: size(version))
            .clipShape(shape)
            .overlay { shape.strokeBorder(here ? NativeAgentShell.text : NativeAgentShell.hairline, lineWidth: here ? 1.5 : 0.5) }
            .overlay(alignment: .topTrailing) {
                if version.said != nil {
                    Circle().fill(.white).overlay { Circle().strokeBorder(.black.opacity(0.6), lineWidth: 0.5) }
                        .frame(width: 6, height: 6).padding(NativeAgentSpacing.hair)
                }
            }
            .opacity(here ? 1 : 0.6)
            .animation(NativeAgentMotion.quick) { $0.scaleEffect(here ? 1 : 0.94) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((isTry ? "Try " : "Version ") + version.version + (version.said == nil ? "" : ", you said something of it"))
            .accessibilityValue(MadePictures.of(version.handle).gone ?? "")
            .accessibilityAddTraits(here ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { press(version) }
    }
}
