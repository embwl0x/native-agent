import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `FaceSourceView.swift` | `FaceSourceView`: a view block drawn in the face's content layer at its section's width, its frame from aspect or height before any pixel arrives, continuous corners (by default the pane's own less its inset, never under the inline radius) and no border (a hairline under Increase Contrast), what its source was admitted as (a picture fading in, a movie, a live page, a document through Quick Look, a Make piece) or a quiet named state saying what and why (a failure to load noted for the agent's pane.read), its caption beneath, one VoiceOver label; a movie, page or Make mockup of a live pane stands here but belongs to `FaceSourcePages`, told where it is (`FaceSourceSpot`) and whether it is in sight (its page or chat shown and the block scrolled into view) and seen (its window uncovered too), any other source owned by its own view, and an offscreen drawing shows an admitted picture and names the rest |

struct FaceSourceView: View {
    let key: String
    let view: PartFace.Viewport
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.quietOffscreenRead) private var offscreen
    @Environment(\.facePageStage) private var pageStage
    @Environment(\.chatStage) private var chatStage
    @Environment(\.faceHoldsDocuments) private var holds
    @State private var windowShown = false
    @State private var inView = true

    static let radius = max(ShellRadius.pane - FacePageView.standaloneInset, ShellRadius.inline)

    private var here: Bool { inView && pageStage.shown && chatStage.shown }
    private var shown: Bool { windowShown && here }

    private func spot(_ seen: PartFace.Seen) -> FaceSourceSpot? {
        guard holds, !offscreen, let place = seen.place, place.hasSuffix("#" + key), place.count > key.count + 1 else { return nil }
        return FaceSourceSpot(seen: seen, page: String(place.dropLast(key.count + 1)), key: key, here: here, shown: shown)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: view.r.map { CGFloat($0) } ?? Self.radius, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            holder
                .overlay { content }
                .clipShape(shape)
                .overlay { if contrast == .increased { shape.strokeBorder(.secondary, lineWidth: 1) } }
                .background(FaceWindowWatch(shown: $windowShown))
                .onScrollVisibilityChange(threshold: 0.05) { inView = $0 }
                .accessibilityElement(children: view.seen?.medium == "page" ? .contain : .ignore)
                .accessibilityLabel(view.alt ?? view.seen?.said ?? view.src ?? "View")
            if let caption = view.caption {
                Text(caption).font(ShellType.label).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var holder: some View {
        if let height = view.height {
            Color.clear.frame(maxWidth: .infinity).frame(height: height)
        } else {
            Color.clear.frame(maxWidth: .infinity).aspectRatio(view.aspect ?? PartFace.Viewport.defaultAspect, contentMode: .fit)
        }
    }

    @ViewBuilder private var content: some View {
        if let seen = view.seen {
            if let refused = seen.refused {
                FaceSourceState(title: seen.name, detail: "Not shown: " + refused)
            } else if offscreen || (seen.live && spot(seen) == nil), seen.medium != "still", !(seen.medium == "piece" && seen.grant != nil) {
                FaceSourceState(title: seen.name, detail: "Shown live on screen only.")
            } else {
                Group {
                    switch seen.medium {
                    case "still": FaceSourceStill(seen: seen, cover: view.fit == "cover", shown: shown)
                    case "motion": if let spot = spot(seen) { FaceSourceMovie(spot: spot, view: view) }
                    case "page": if let spot = spot(seen) { FaceSourceWeb(spot: spot, view: view) }
                    case "piece" where offscreen: FaceSourceStill(seen: seen, cover: view.fit == "cover", shown: false)
                    case "piece": PageMakePreview(reference: seen.piece ?? "", version: seen.version ?? "", spot: spot(seen))
                    default: FaceSourceDocument(seen: seen)
                    }
                }
                .id(seen.key)
            }
        } else {
            FaceSourceState(title: view.src ?? "No source yet",
                            detail: view.src == nil ? "Its read has not given one." : "Shown only on a live pane; this one was not admitted here.")
        }
    }
}

struct FaceSourceState: View {
    let title: String
    let detail: String?

    var body: some View {
        ZStack {
            Rectangle().fill(.foreground.opacity(0.06))
            VStack(spacing: NativeAgentSpacing.xs) {
                Text(title).font(ShellType.labelMedium).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let detail {
                    Text(detail).font(ShellType.label).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(3)
                }
            }
            .padding(NativeAgentSpacing.md)
        }
    }
}

struct FaceSourceStill: View {
    let seen: PartFace.Seen
    let cover: Bool
    let shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.quietOffscreenRead) private var offscreen
    private var stills: FaceSourceStills { .shared }

    private var ready: Bool {
        if case .ready? = stills.state(seen) { return true }
        return false
    }

    private var failure: String? {
        if case .failed(let why)? = stills.state(seen) { return why }
        return nil
    }

    var body: some View {
        ZStack {
            switch stills.state(seen) {
            case .ready(let still)?:
                Group {
                    if let animated = still.animated, !reduceMotion {
                        FaceSourceAnimated(data: animated, animates: shown)
                            .aspectRatio(CGSize(width: still.image.width, height: still.image.height), contentMode: cover ? .fill : .fit)
                    } else {
                        Image(decorative: still.image, scale: 1).resizable().aspectRatio(contentMode: cover ? .fill : .fit)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            case .failed(let why)?:
                FaceSourceState(title: seen.name, detail: why)
            default:
                Rectangle().fill(.foreground.opacity(0.06))
            }
        }
        .animation(NativeAgentMotion.crossfade, value: ready)
        .onChange(of: failure, initial: true) { if !offscreen { FaceSourcePages.note(seen, failure) } }
        .onAppear { stills.hold([seen]) }
        .onDisappear {
            stills.release([seen])
            if !offscreen { FaceSourcePages.note(seen, nil) }
        }
        .onChange(of: seen) { old, new in
            stills.hold([new])
            stills.release([old])
        }
    }
}

private struct FaceSourceAnimated: NSViewRepresentable {
    let data: Data
    let animates: Bool

    func makeCoordinator() -> Shown { Shown() }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleAxesIndependently
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if context.coordinator.data != data {
            context.coordinator.data = data
            view.image = NSImage(data: data)
        }
        if view.animates != animates { view.animates = animates }
    }

    final class Shown {
        var data: Data?
    }
}

private struct FaceSourceDocument: View {
    let seen: PartFace.Seen
    @State private var opened: FaceResourceAccess.Opened?
    @State private var failure: String?

    var body: some View {
        Group {
            if let opened { ThingQuickLook(url: opened.url, plays: false) }
            else if let failure { FaceSourceState(title: seen.name, detail: failure) }
            else { Rectangle().fill(.foreground.opacity(0.06)) }
        }
        .onChange(of: failure, initial: true) { FaceSourcePages.note(seen, failure) }
        .task {
            guard let grant = seen.grant else { failure = "I was given no file to show."; return }
            do {
                let made = try await FaceResourceAccess.resolve(grant)
                guard !Task.isCancelled else {
                    if made.scoped { made.url.stopAccessingSecurityScopedResource() }
                    return
                }
                opened = made
            } catch { failure = error.localizedDescription }
        }
        .onDisappear {
            if let opened, opened.scoped { opened.url.stopAccessingSecurityScopedResource() }
            opened = nil
            FaceSourcePages.note(seen, nil)
        }
    }
}
