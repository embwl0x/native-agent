import AppKit
import Foundation
import ImageIO
import NativeAgentShared
import SwiftUI
// Blueprint: | `TurnFace+View.swift` | Session-keyed turn slot reads, the chosen conversation's turn shown for as long as it is chosen (`showTurn`), and rendering of encoded preview images |

extension AppModel {
    func turnFace(for sessionID: String) -> TurnFace? {
        face.slot(.turn(session: sessionID)).value(as: TurnFace.self)
    }

    func turnPart<Part: Equatable>(_ name: String, for sessionID: String, _ part: @escaping (TurnFace?) -> Part) -> Part {
        face.slot(.turn(session: sessionID)).select(name, as: TurnFace.self, part)
    }

    var turnSessionsFace: TurnSessionsFace? {
        face.slot(.turns).value(as: TurnSessionsFace.self)
    }

    func showTurn(of session: String) -> Task<Void, Never> {
        Task { [weak self, client] in
            do { try await FaceObservationSubscription().observe(.key(.turn(session: session)), client: client) }
            catch { if !Task.isCancelled { self?.setFailureStatus(error, action: "follow my turn in a conversation") } }
        }
    }

    func showChosenTurn() {
        let choices = Observations { [weak self] in self?.activeChatSessionId }
        Task { [weak self] in
            var shown: (session: String, task: Task<Void, Never>)?
            for await session in choices {
                if session == shown?.session { continue }
                let left = shown?.task
                shown = nil
                if let session, !session.isEmpty, let self { shown = (session, showTurn(of: session)) }
                left?.cancel()
                if session == nil { return }
            }
        }
    }
}

struct TurnPreviewImage: View {
    let data: Data
    let caption: String
    @Environment(\.quietCaptureSession) private var capture
    @State private var image: NSImage?
    @State private var failure: String?
    @State private var decodedData: Data?

    private var thing: FaceResolvedAttachment {
        FaceResolvedAttachment(id: "screen-\(data.hashValue)", message: "", kind: "image",
                               title: caption.isEmpty ? "Screen" : caption, text: nil, resource: nil, card: nil, failure: nil,
                               preview: TranscriptAttachmentPreview(png: data))
    }

    var body: some View {
        Group {
            if let capture, capture.screenData == data, let image = capture.screenImage {
                Image(nsImage: image).resizable().accessibilityLabel(caption)
            } else if decodedData == data, let image {
                Image(nsImage: image).resizable().accessibilityLabel(caption).opensThing(thing)
            } else if decodedData == data, let failure {
                Text(failure).font(ShellType.caption).foregroundStyle(ShellInk.quiet)
            } else {
                Color.clear.accessibilityLabel("Reading the screen preview…")
            }
        }
        .task(id: data) {
            guard capture == nil else { return }
            image = nil
            failure = nil
            let decoded = await Self.decode(data)
            guard !Task.isCancelled else { return }
            decodedData = data
            if let decoded { image = decoded }
            else { failure = "The screen preview image is unreadable." }
        }
    }

    @concurrent nonisolated private static func decode(_ data: Data) async -> sending NSImage? {
        let options = [kCGImageSourceShouldCache: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}
