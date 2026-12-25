import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `DeskFaceEditors.swift` | The shown Desk's editors, its note form shared with search and its Find item request for the window or HUD palette |

@MainActor struct DeskFaceEditors: ViewModifier {
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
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
                else { sheets.unregisterEditor(mountID) }
            }
            .onDisappear { sheets.unregisterEditor(mountID) }
            .pageSheet(item: Binding(get: { sheets.note.map(NoteTarget.init) }, set: { sheets.note = $0?.id })) { target in
                DeskFaceNoteSheet(handle: target.id)
            }
            .pageSheet(isPresented: $sheets.newTask) { NewDeskTaskSheet() }
            .pageSheet(item: $sheets.pageSheet) { which in
                DeskPageSheetHost(sheet: which) { sheets.pageSheet = nil }
            }
    }
}

struct DeskFaceNoteSheet: View {
    let handle: String
    var onDone: (() -> Void)? = nil
    @Environment(AppModel.self) private var appModel
    @SheetDismiss private var dismiss
    private var session: FacePageSession { appModel.pageSessions.page("desk-item/" + handle + "/note") }
    private var call: PartFace.Call { .init("desk.note", ["handle": .string(handle)]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShellSheetHeader(title: "Add a note", onDone: onDone ?? { dismiss() })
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
    @ObservationIgnored private var mountedEditors: Set<UUID> = []
    var hasMountedEditor: Bool { !mountedEditors.isEmpty }

    func registerEditor(_ id: UUID) { mountedEditors.insert(id) }
    func unregisterEditor(_ id: UUID) { mountedEditors.remove(id) }
    func disconnect() { mountedEditors.removeAll() }

    func present(_ request: DeskPresentationRequest) throws -> String {
        guard hasMountedEditor else {
            throw PartCallError(code: "mac_window_unavailable", message: "Open Desk on the Mac to use this editor or the clipboard.")
        }
        return try take(request)
    }

    private func take(_ request: DeskPresentationRequest) throws -> String {
        guard note == nil, !newTask, pageSheet == nil else {
            throw PartCallError(code: "editor_in_use", message: "Close the current Desk sheet before opening another Desk editor.")
        }
        switch request {
        case .select:
            return "Selected the Desk item on the Mac."
        case .findItem:
            NotificationCenter.default.post(OpenCommandPaletteRequest(deskOnly: true))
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
        case .copy(let text):
            guard MacClipboard.copy(text) else {
                throw PartCallError(code: "clipboard_unavailable", message: "The Mac clipboard did not accept this reference.")
            }
            return "Copied the reference on the Mac."
        }
    }
}
