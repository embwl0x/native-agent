import NativeAgentShared
import PhotosUI
import SwiftUI
// Blueprint: | `PhoneAsks.swift` | The agent's asks on screen: one at a time above the composer with the question, its one yes, a no and the way to the next, and the camera, the photos or the yes it opens to; closing one leaves it waiting |

struct PhoneAskLine: View {
    private let requests = PhoneRequests.shared
    @State private var aside: [String] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let asks = requests.asks
        let shown = asks.first { !aside.contains($0.id) } ?? aside.lazy.compactMap { id in asks.first { $0.id == id } }.first
        VStack(spacing: 0) {
            if let shown {
                PhoneAskRow(ask: shown, trouble: requests.troubles[shown.id], count: asks.count) {
                    aside.removeAll { $0 == shown.id }
                    aside.append(shown.id)
                }
                .onAppear { requests.visibleAskID = shown.id }
                .onDisappear { if requests.visibleAskID == shown.id { requests.visibleAskID = nil } }
                .id(shown.id)
                .transition(NativeAgentMotion.fade)
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: shown?.id)
    }
}

private struct PhoneAskRow: View {
    let ask: PhoneRequest
    let trouble: String?
    let count: Int
    let next: () -> Void
    private let requests = PhoneRequests.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AlivePalette.needsYou)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(PhoneRequests.question(ask)).font(.subheadline.weight(.semibold)).foregroundStyle(AlivePalette.text).lineLimit(2)
                    if let line = trouble ?? ask.why {
                        Text(line).font(.footnote).foregroundStyle(AlivePalette.secondary).lineLimit(4)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: NativeAgentSpacing.lg) {
                AliveNoteAction(title: yes) { Task { await requests.open(ask.id) } }
                AliveNoteAction(title: "No") { requests.decline(ask) }
                if count > 1 {
                    AliveNoteAction(title: "Next of \(count)", hint: "Leaves this one waiting and shows the next", action: next)
                }
            }
            .padding(.leading, AliveMetrics.dot + NativeAgentSpacing.lg)
        }
        .padding(.horizontal, NativeAgentSpacing.md)
        .padding(.top, NativeAgentSpacing.sm)
    }

    private var symbol: String {
        switch ask.kind {
        case .currentLocation: "location"
        case .capturePhoto: "camera"
        default: "photo"
        }
    }

    private var yes: String {
        switch ask.kind {
        case .currentLocation: "Share"
        case .capturePhoto: "Open camera"
        default: "Choose"
        }
    }
}

struct PhoneAsks: ViewModifier {
    private let requests = PhoneRequests.shared
    @State private var photo: PhotosPickerItem?
    @State private var photoAsk: PhoneRequest?

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { requests.presented ?? asked(.currentLocation) }, set: { if $0 == nil { requests.opened = nil } })) { request in
                PhoneRequestSheet(request: request)
                    .id(request.id)
            }
            .fullScreenCover(item: Binding(get: { asked(.capturePhoto) }, set: { if $0 == nil { requests.opened = nil } })) { request in
                PhoneCamera { image in
                    guard let image else { requests.opened = nil; return }
                    requests.answer(request) { await requests.finishPhoto(.image(image), request: request) }
                }
                .ignoresSafeArea()
            }
            .photosPicker(isPresented: Binding(get: { asked(.pickPhoto) != nil }, set: { if !$0 { requests.opened = nil } }),
                          selection: $photo, matching: .images)
            .onChange(of: requests.opened?.id) { _, _ in
                if let ask = asked(.pickPhoto) { photoAsk = ask }
            }
            .onChange(of: photo) { _, item in
                guard let item, let ask = photoAsk else { return }
                photo = nil
                requests.answer(ask) { await requests.picked(item, request: ask) }
            }
    }

    private func asked(_ kind: PhoneRequest.Kind) -> PhoneRequest? {
        requests.opened.flatMap { $0.kind == kind ? $0 : nil }
    }
}
