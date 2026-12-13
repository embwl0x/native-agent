import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `DeskFaceEditors.swift` | Mounted Desk editors await chat draft receipts; notes commit through the body owner |

@MainActor struct DeskFaceEditors: ViewModifier {
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    private struct NoteTarget: Identifiable {
        let id: String
    }
    @State private var sheets = DeskWindowPresentation.shared
    @State private var mountID = UUID()
    func body(content: Content) -> some View { preferenceContent(content) }

    private func preferenceContent(_ content: Content) -> some View {
        @Bindable var sheets = sheets
        return content
            .onAppear { if !quietOffscreenRead { sheets.registerEditor(mountID) } }
            .onDisappear { sheets.unregisterEditor(mountID) }
            .sheet(item: Binding(get: { sheets.note.map(NoteTarget.init) }, set: { sheets.note = $0?.id })) { target in
                DeskFaceNoteSheet(handle: target.id)
            }
            .sheet(isPresented: $sheets.newTask) { NewDeskTaskSheet() }
            .sheet(isPresented: $sheets.finding, onDismiss: answerPalette) {
                CommandPaletteView(isPresented: $sheets.finding, desk: DeskPaletteScope(
                    onSelect: select, onCommand: { sheets.paletteAction = $0 }))
            }
            .alert("Desk", isPresented: Binding(get: { sheets.actionMessage != nil }, set: { if !$0 { sheets.actionMessage = nil } })) {
                Button("OK") { sheets.actionMessage = nil }
            } message: {
                Text(sheets.actionMessage ?? "")
            }
            .sheet(item: $sheets.pageSheet) { which in
                DeskPageSheetHost(sheet: which) { sheets.pageSheet = nil }
            }
            .onMessage(OpenCommandPaletteRequest.self) { _ in
                guard !quietOffscreenRead else { return }
                sheets.finding = true
            }
    }

    private func select(_ handle: String) {
        Task {
            do {
                try FaceWindowReply.check(await appModel.client.act(.deskCommand(.init(command: "select", handle: handle, arguments: [:]))))
                sheets.actionMessage = "Desk item selected."
            }
            catch { sheets.actionMessage = error.localizedDescription }
        }
    }

    private func answerPalette() {
        guard let command = sheets.paletteAction else { return }
        sheets.paletteAction = nil
        Task {
            do {
                let reply = try await appModel.client.act(.deskCommand(command))
                if command.command == "close", case .object(let receipt) = try FaceWindowReply.value(reply),
                   case .string(let confirmation)? = receipt["confirmation"] {
                    sheets.actionMessage = confirmation
                } else { sheets.actionMessage = try FaceWindowReply.message(reply) }
            }
            catch { sheets.actionMessage = error.localizedDescription }
        }
    }
}

private struct DeskFaceNoteSheet: View {
    let handle: String
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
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
            .padding(NativeAgentSpacing.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .shellSheetFrame(.form)
        .macFaceStyle()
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
    var actionMessage: String?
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
