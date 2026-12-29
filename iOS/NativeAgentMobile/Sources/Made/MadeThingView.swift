import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `MadeThingView.swift` | A made thing filling the screen: what the conversation already showed of it at once, then the real file, drawn as itself, with the system share sheet on that file, one line for what could not come, and an area held on it taken to the conversation as what the next words are about |

struct MadeThingView: View {
    let thing: MadeThing
    private let preview: ChatAttachmentSummary?
    private let fromSearch: Bool
    @State private var fetch: MadeFetch
    @State private var picture: UIImage?
    @State private var pressed: Display?
    @State private var returned = false

    private struct Display {
        let file: URL
        let version: Int?
        let revision: String
    }

    private var display: Display? {
        pressed ?? fetch.file.map { Display(file: $0, version: fetch.version, revision: fetch.revision) }
    }

    init(thing: MadeThing, preview: ChatAttachmentSummary?, shown: UIImage?, source: ConversationFile.Source? = nil) {
        self.thing = thing
        self.preview = preview
        fromSearch = source != nil
        _picture = State(initialValue: shown)
        _fetch = State(initialValue: MadeFetch.of(thing, source: source ?? preview?.source ?? .current))
    }

    var body: some View {
        ZStack {
            if let display {
                if matches(display) {
                    MadeFileView(file: display.file, title: thing.title, holding: holding(display)).id(display.file).transition(NativeAgentMotion.fade)
                } else {
                    Text("I can’t open the copy you marked on this \(PhoneDevice.name).").font(.callout).foregroundStyle(AlivePalette.secondary)
                }
            } else if let picture {
                Image(uiImage: picture).resizable().scaledToFit().accessibilityLabel(thing.title)
            } else if fetch.trouble == nil {
                VStack(spacing: NativeAgentSpacing.md) {
                    Image(systemName: thing.symbol).font(.largeTitle).foregroundStyle(AlivePalette.secondary)
                    Text(reference ?? "On its way from your Mac").font(.callout).foregroundStyle(AlivePalette.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(NativeAgentMotion.standard, value: fetch.file)
        .safeAreaInset(edge: .bottom) { foot }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let display, matches(display) {
                ToolbarItem(placement: .primaryAction) { ShareLink(item: display.file) }
            }
        }
        .task { await fetch.open() }
        .task { if picture == nil { picture = await preview?.decodedPicture() } }
    }

    private func matches(_ display: Display) -> Bool {
        guard let spot = thing.returning else { return true }
        guard let rendition = spot.rendition else { return false }
        switch (thing.subject, rendition) {
        case (.attachment, .chat(let stamp)), (.piece, .file(let stamp)), (.piece, .smaller(let stamp)): return stamp == display.revision
        default: return false
        }
    }

    private func holding(_ display: Display) -> SpotHolding? {
        guard let pairing = fetch.pairing, pairing == iCloudSyncEngine.shared.pairingFingerprint,
              let held = thing.held(display.file, version: display.version) else { return nil }
        let rendition: InHand.Rendition
        let subject: MadeThing.Subject
        if let made = held.made {
            subject = .piece(ref: made.ref, version: made.version)
            rendition = .chat(display.revision)
        } else if case .piece(let ref, _) = thing.subject {
            subject = .piece(ref: ref, version: display.version)
            rendition = .file(display.revision)
        } else {
            subject = thing.subject
            rendition = .chat(display.revision)
        }
        let key = MadeThing.Mark(pairing: pairing, subject: subject, rendition: rendition)
        let saved = returned ? nil : thing.returning
        return SpotHolding(spot: saved ?? PhoneRoom.shared.spots[key], pressing: { pressed = $0 ? display : nil }) { now in
            guard pairing == iCloudSyncEngine.shared.pairingFingerprint else { return }
            returned = true
            var mark = now
            mark?.rendition = rendition
            PhoneRoom.shared.spots[key] = mark
            if let mark { PhoneRoom.shared.ask(.about(held.pointing(at: mark))) }
        }
    }

    private var title: String {
        guard case .piece = thing.subject, let file = display?.file else { return thing.title }
        return file.deletingPathExtension().lastPathComponent
    }

    private var reference: String? {
        if fromSearch { return "I have the reference on this \(PhoneDevice.name). I’m looking for the file." }
        return nil
    }

    @ViewBuilder private var foot: some View {
        if let trouble = fetch.trouble {
            let detail = reference != nil && fetch.file == nil
                ? "I have only the reference" + (picture == nil ? "" : " and a preview") + " on this \(PhoneDevice.name). " + trouble
                : fetch.file == nil && picture == nil ? trouble : "This is the copy I have here. " + trouble
            AliveNotice(message: detail,
                        systemImage: "icloud.slash", action: ("Try again", {
                            if fetch.pairing == nil { fetch = MadeFetch.of(thing, source: fetch.source) }
                            Task { await fetch.open() }
                        }))
                .padding(NativeAgentSpacing.lg)
        } else if fetch.isAsking, fetch.here > 0, fetch.here < 1 {
            ProgressView(value: fetch.here)
                .tint(AlivePalette.text)
                .padding(NativeAgentSpacing.lg)
                .accessibilityLabel("Coming over from your Mac")
        }
    }
}
