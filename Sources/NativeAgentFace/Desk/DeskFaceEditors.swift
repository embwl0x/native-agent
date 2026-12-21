import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `DeskFaceEditors.swift` | A shown Desk page's editors await chat draft receipts (a Desk page kept hidden holds no editor, answers no palette request and closes its Find item when left); notes commit through the body owner; a selection is a passing notice, and any other Desk command outcome or failure stays over the page in full words, announced to VoiceOver, until the user dismisses it |

@MainActor struct DeskFaceEditors: ViewModifier {
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.hudInk) private var inHUD
    @Environment(\.facePageStage) private var pageStage
    private var pageShown: Bool { pageStage.shown }
    private struct NoteTarget: Identifiable {
        let id: String
    }
    @State private var sheets = DeskWindowPresentation.shared
    @State private var mountID = UUID()
    func body(content: Content) -> some View { preferenceContent(content) }

    private func preferenceContent(_ content: Content) -> some View {
        @Bindable var sheets = sheets
        return content
            .onAppear { if pageShown, !quietOffscreenRead { sheets.registerEditor(mountID) } }
            .onChange(of: pageShown) { _, shown in
                if shown, !quietOffscreenRead { sheets.registerEditor(mountID) }
                else { sheets.unregisterEditor(mountID); sheets.finding = false }
            }
            .onDisappear { sheets.unregisterEditor(mountID) }
            .pageSheet(item: Binding(get: { sheets.note.map(NoteTarget.init) }, set: { sheets.note = $0?.id })) { target in
                DeskFaceNoteSheet(handle: target.id)
            }
            .pageSheet(isPresented: $sheets.newTask) { NewDeskTaskSheet() }
            .sheet(isPresented: Binding(get: { sheets.finding && pageShown }, set: { sheets.finding = $0 }), onDismiss: answerPalette) {
                CommandPaletteView(isPresented: $sheets.finding, desk: DeskPaletteScope(
                    onSelect: select, onCommand: { sheets.paletteAction = $0 }))
            }
            .pageSheet(item: $sheets.pageSheet) { which in
                DeskPageSheetHost(sheet: which) { sheets.pageSheet = nil }
            }
            .onMessage(OpenCommandPaletteRequest.self) { _ in
                guard !quietOffscreenRead, pageShown, inHUD == HUDController.shared.isOn else { return }
                sheets.finding = true
            }
            .overlay(alignment: .top) {
                if let notice = sheets.notice {
                    DeskNoticeView(notice: notice) { if sheets.notice?.id == notice.id { sheets.notice = nil } }
                        .transition(NativeAgentMotion.fade)
                }
            }
    }

    private func select(_ handle: String) {
        Task {
            do {
                try FaceWindowReply.check(await appModel.client.act(.deskCommand(.init(command: "select", handle: handle, arguments: [:]))))
                appModel.systemToasts.push(success: "Desk item selected.")
            }
            catch { sheets.notice = DeskNotice(words: error.localizedDescription, trouble: true) }
        }
    }

    private func answerPalette() {
        guard let command = sheets.paletteAction else { return }
        sheets.paletteAction = nil
        Task {
            do {
                let reply = try await appModel.client.act(.deskCommand(command))
                let words: String?
                if command.command == "close", case .object(let receipt) = try FaceWindowReply.value(reply),
                   case .string(let confirmation)? = receipt["confirmation"] {
                    words = confirmation
                } else { words = try FaceWindowReply.message(reply) }
                if let words { sheets.notice = DeskNotice(words: words, trouble: false) }
            }
            catch { sheets.notice = DeskNotice(words: error.localizedDescription, trouble: true) }
        }
    }
}

struct DeskNotice: Equatable, Identifiable {
    let id = UUID()
    let words: String
    let trouble: Bool
}

private struct DeskNoticeView: View {
    let notice: DeskNotice
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.md) {
            Text(notice.words)
                .font(ShellType.label)
                .foregroundStyle(notice.trouble ? NativeAgentShell.trouble : NativeAgentShell.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Dismiss", action: dismiss)
                .font(ShellType.label)
                .buttonStyle(.shellPlain)
        }
        .frame(maxWidth: NativeAgentShellLayout.replyMaxWidth, alignment: .leading)
        .padding(.horizontal, NativeAgentSpacing.lg)
        .padding(.vertical, NativeAgentSpacing.md)
        .shellCard()
        .padding(NativeAgentSpacing.lg)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desk.notice")
        .onChange(of: notice.id, initial: true) { AccessibilityNotification.Announcement(notice.words).post() }
    }
}

private struct DeskFaceNoteSheet: View {
    let handle: String
    @Environment(AppModel.self) private var appModel
    @SheetDismiss private var dismiss
    private var session: FacePageSession { appModel.pageSessions.page("desk-item/" + handle + "/note") }
    private var call: PartFace.Call { .init("desk.note", ["handle": .string(handle)]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShellSheetHeader(title: "Add a note", onDone: { dismiss() })
            FaceView(face: PartFace(sections: [
                .init(id: "note", rows: [], block: .init(kind: "form", key: "desk-note/" + handle, fields: [
                    .init(id: "text", label: "Note", kind: "lines", value: .string(""), placeholder: "Note…", required: true),
                ], submit: [.init(id: "add", label: "Add", role: .primary, call: call)])),
            ]), door: door, session: session)
            .padding(NativeAgentSpacing.lg)
            .scrollsInPlace()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .shellSheetFrame(.form)
        .sheetFaceStyle()
    }

    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: { _ in }, waitingOn: "the Desk note", perform: { submission in
            guard !submission.checking else {
                return .interrupted(WireFailure(code: "desk_note_unconfirmed",
                    message: "Read this Desk item to check whether the note was added before submitting again.", cause: nil, effects: .unknown))
            }
            guard submission.action == "add", submission.expectedCall == call,
                  let values = submission.values, case .string(let submitted)? = values["text"] else {
                return .interrupted(WireFailure(code: "desk_note_form_invalid",
                    message: "Open the note form again; its text is missing.", cause: nil, effects: .none))
            }
            let text = submitted.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                return .interrupted(WireFailure(code: "desk_note_required", message: "Enter a note.", cause: nil, effects: .none,
                                                fields: ["text": "Enter a note."]))
            }
            do {
                let result = try FaceWindowReply.committed(await appModel.client.act(.addDeskNote(handle: handle, text: text)))
                var words = "Note added."
                if case .object(let fields) = result.value, case .object(let proof)? = fields["world_evidence"],
                   case .string(let reason)? = proof["reason"] { words += " " + reason }
                return .init(words: words, failure: result.publicationFailure, effects: result.effects, accepted: true,
                             committed: [.init(id: "text", value: .string(submitted))])
            } catch { return .interrupted(error) }
        })
    }
}

@MainActor @Observable final class DeskWindowPresentation {
    static let shared = DeskWindowPresentation()
    var note: String?
    var pageSheet: DeskPageSheet?
    var newTask = false
    var finding = false
    var paletteAction: DeskCommandRequest?
    var notice: DeskNotice?
    @ObservationIgnored private var mountedEditors: Set<UUID> = []
    var hasMountedEditor: Bool { !mountedEditors.isEmpty }

    func registerEditor(_ id: UUID) { mountedEditors.insert(id) }
    func unregisterEditor(_ id: UUID) { mountedEditors.remove(id) }
    func disconnect() { mountedEditors.removeAll() }

    func present(_ request: DeskPresentationRequest, appModel: AppModel) async throws -> String {
        guard hasMountedEditor else {
            throw PartCallError(code: "mac_window_unavailable", message: "Open Desk on the Mac to use this editor or the clipboard.")
        }
        return try await take(request, appModel: appModel)
    }

    private func take(_ request: DeskPresentationRequest, appModel: AppModel) async throws -> String {
        guard note == nil, !newTask, pageSheet == nil, !finding else {
            throw PartCallError(code: "editor_in_use", message: "Close the current Desk sheet before opening another Desk editor.")
        }
        switch request {
        case .select:
            return "Selected the Desk item on the Mac."
        case .findItem:
            finding = true
            return "Opened Find item on the Mac."
        case .newTask:
            newTask = true
            return "Opened New task on the Mac."
        case .note(let handle):
            note = handle
            return "Opened the note editor on the Mac."
        case .research:
            pageSheet = .research
            return "Opened research on the Mac."
        case .reply(let handle):
            let result = try await appModel.prepareChatDraft("About Desk item " + handle)
            guard result.disposition == .applied else {
                throw PartCallError(code: "composer_edit_conflict", message: "The composer changed. Its existing draft was preserved.")
            }
            return "Opened a chat draft about this item on the Mac."
        case .copy(let text):
            guard MacClipboard.copy(text) else {
                throw PartCallError(code: "clipboard_unavailable", message: "The Mac clipboard did not accept this reference.")
            }
            return "Copied the reference on the Mac."
        }
    }
}
