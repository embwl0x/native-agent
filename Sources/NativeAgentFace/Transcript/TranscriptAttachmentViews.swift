import Foundation
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptAttachmentViews.swift` | Resolved conversation attachments, a movie, a document, a page or a 3D object as itself, a shown view in its place, the rows of the settings a turn changed, the row of the open thing some words stand for, Inbox acts and contact-thread feed presentation |

struct TranscriptAttachmentRoot: View {
    let box: TranscriptAttachmentBox

    var body: some View {
        if let environment = box.environment {
            TranscriptAttachmentFrame(resized: { box.resized() }) {
                TranscriptAttachmentBody(box: box)
                    .environment(\.asksAbout, box.asks)
                    .environment(\.findMarks, box.findMarks)
                    .environment(\.findLanded, box.foundLanded)
                    .coordinateSpace(.named(FindMarks.space))
            }
                .accessibilityElement(children: .contain)
                .hudWords(environment.hudInk)
                .macFaceStyle()
                .environment(\.pageSheetStage, nil)
                .environment(\.self, environment)
        }
    }
}

private struct TranscriptAttachmentBody: View {
    let box: TranscriptAttachmentBox

    @ViewBuilder var body: some View {
        switch box.model {
        case .resolved(let attachment, let ref, let role, let retries):
            TranscriptResolvedAttachmentView(attachment: attachment, reference: ref, role: role,
                                             playback: box.playback, inSight: box.inSight, retry: retries ? box.retry : nil)
        case .table(_, let contents):
            ChatMarkdownTableView(contents: contents, look: box.look, tell: box.tell, turns: box.turns, resized: box.resized,
                                  sought: box.sought, landed: box.rowLanded)
        case .things(let things, let tiles): if !things.isEmpty { TranscriptThingRow(things: things, tiles: tiles) }
        case .settings(let changes): TranscriptSettingRows(changes: changes, inSight: box.inSight, takeBack: box.takeBack)
        case .reading(.open):
            ShellLoadingState(text: "Reading how this stands…")
                .frame(maxWidth: .infinity, minHeight: NativeAgentShellLayout.controlHeight, alignment: .leading)
        case .reading:
            ShellLoadingState(text: "Reading what this step made…")
                .frame(maxWidth: .infinity, minHeight: TranscriptThingRow.tileHeight, maxHeight: TranscriptThingRow.tileHeight, alignment: .leading)
        case .sent(let attachments):
            HStack(spacing: NativeAgentSpacing.xs) {
                ForEach(attachments.indices, id: \.self) { index in
                    Label(attachments[index].name, systemImage: attachments[index].mimeType.hasPrefix("image/") ? "photo" : "doc")
                        .font(ShellType.labelMedium).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, NativeAgentSpacing.sm).padding(.vertical, NativeAgentSpacing.xs)
                        .houseInset(in: RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous))
                        .plateWords()
                }
            }
        case .held(let hold, let message):
            SentMessageFoot(hold: hold) { box.resolveSent(message, $0) }
        case .waiting(let detail): Text(detail).font(ShellType.label).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
        case .unavailable(let detail): Text(detail).font(ShellType.label).foregroundStyle(ShellInk.trouble).textSelection(.enabled)
        }
    }
}

private struct TranscriptResolvedAttachmentView: View {
    let attachment: FaceResolvedAttachment
    let reference: TranscriptAttachmentRef
    let role: String
    let playback: VoiceNotePlayback
    let inSight: Bool
    let retry: ((String) -> Void)?
    @Environment(AppModel.self) private var appModel
    @Environment(\.transcriptOpenSettings) private var openSettings
    @State private var feedback: String?
    @State private var session = FacePageSession()
    @State private var activityTarget: ActivityTarget?
    @Environment(\.findMarks) private var found

    private struct ActivityTarget: Identifiable {
        let reference: WorkOverviewReference
        var id: String { reference.kind.rawValue + ":" + reference.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if let failure = attachment.failure {
                Text(failure.localizedDescription, found: found, .failure).landsFound(found, .failure)
                    .font(ShellType.label).foregroundStyle(ShellInk.trouble).textSelection(.enabled)
            }
            content
            if let feedback { Text(feedback).font(ShellType.label).textSelection(.enabled) }
        }
        .frame(maxWidth: NativeAgentShellLayout.replyMaxWidth, alignment: .leading)
        .accessibilityLabel(attachment.title)
        .sheet(item: $activityTarget) { target in
            MacWorkOverviewDetail(reference: target.reference) { activityTarget = nil }
        }
    }

    @ViewBuilder private var content: some View {
        switch reference {
        case .image: MessageLocalImageAttachmentView(attachment: attachment)
        case .voice:
            if let resource = attachment.resource, let transcript = attachment.text {
                VoiceNoteBubble(id: attachment.id, transcript: transcript, isOwn: role == "user", speaker: attachment.title,
                                playback: playback) {
                    try await TranscriptResource.url(resource)
                }
            } else if attachment.failure == nil {
                Text("I'm still getting this voice note and its transcript.").font(ShellType.label).foregroundStyle(ShellInk.quiet) }
        case .file where attachment.shape != nil && attachment.failure == nil: MessageLocalImageAttachmentView(attachment: attachment, inSight: inSight)
        case .file: MessageAttachmentChipView(attachment: attachment)
        case .card, .approval, .trouble:
            if let face = attachment.card {
                FaceView(face: face, door: appModel.pageDoor(page: "inbox", open: open), session: session)
                    .plateWords()
                    .onAppear { session.notice = { words in feedback = words } }
            } else {
                Text(attachment.text ?? "I'm still getting this request ready to show; not seeing it doesn't mean it's done.",
                     found: found)
                    .landsFound(found)
                    .font(ShellType.label)
                    .textSelection(.enabled)
            }
            if case .card = reference, let card = attachment.secureCard {
                CardChrome(card: card)
                    .plateWords()
            }
            if case .trouble = reference {
                HStack(spacing: NativeAgentSpacing.xs) {
                    if let retry { Button("Retry reply") { retry(attachment.message) } }
                    Button("Open Settings", action: openSettings)
                }
                .buttonStyle(.shellPlain)
                .font(ShellType.labelMedium)
            }
        case .envelope:
            Text(attachment.text ?? "I'm still getting this message ready to show.", found: found).landsFound(found)
                .font(ShellType.label).textSelection(.enabled)
        case .view:
            if let drawing = attachment.view { TranscriptViewPlace(drawing: drawing, inSight: inSight, open: open) }
            else if attachment.failure == nil {
                Text("I'm still getting this view ready to show.").font(ShellType.label).foregroundStyle(ShellInk.quiet)
            }
        case .open:
            if let face = attachment.card {
                FaceView(face: face, door: appModel.pageDoor(page: "desk", open: open), session: session)
                    .plateWords()
                    .onAppear { session.notice = { words in feedback = words } }
            }
        case .table, .images, .shown, .settings: EmptyView()
        }
    }

    private func open(_ link: String) {
        feedback = nil
        Task {
            do { _ = try await MacFaceLinks.follow(link, appModel: appModel) { activityTarget = ActivityTarget(reference: $0) } }
            catch { feedback = error.localizedDescription }
        }
    }
}

struct TranscriptOpenSettingsKey: EnvironmentKey {
    static let defaultValue: @Sendable @MainActor () -> Void = {}
}

extension EnvironmentValues {
    var transcriptOpenSettings: @Sendable @MainActor () -> Void {
        get { self[TranscriptOpenSettingsKey.self] }
        set { self[TranscriptOpenSettingsKey.self] = newValue }
    }
}

enum TranscriptFaceReply {
    static var unexpected: WireFailure {
        WireFailure(code: "unexpected_transcript_reply", message: "The body returned an unexpected transcript reply.",
                    cause: "Inspect the face act handler and its reply contract.", effects: .unknown)
    }

    static func acknowledged(_ reply: FaceActReply) throws {
        switch reply {
        case .acknowledged: return
        case .failed(let failure), .refused(let failure): throw failure
        default: throw unexpected
        }
    }

    static func success(_ reply: FaceActReply) throws {
        switch reply {
        case .acknowledged, .accepted, .result: return
        case .committed(let committed):
            if let failure = committed.publicationFailure { throw failure }
        case .voice(let voice):
            if case .unavailable(let failure) = voice.state { throw failure }
        case .failed(let failure), .refused(let failure): throw failure
        default: throw unexpected
        }
    }
}
