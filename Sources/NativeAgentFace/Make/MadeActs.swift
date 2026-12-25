import AppKit
import NativeAgentShared
import SwiftUI
import UniformTypeIdentifiers
// Blueprint: | `MadeActs.swift` | `MadeActs`: what can be done with one made version, bound to that version, or to the one its last change by hand earns, which is waited for: save it to the conversation's project folder, by that folder's name, or to a place the user picks; ask about it with the cell or card pointed at; copy it; make it again from all it was made from, or from its words alone when a picture it used is gone; ask for variations; each with its own receipt; a change that was refused is offered to be saved again first; what needs the version's file is off, with the reason, while the file is missing |

struct MadeActs: View {
    enum Again { case began, landed(String), ended }

    let version: FaceMakeVersion
    let noFile: String?
    let again: @MainActor (Again) -> Void
    @Environment(AppModel.self) private var appModel
    @State private var project: ResourceGrant?
    @State private var alone = false

    var body: some View {
        FaceView(face: WorkPaneFace.make(version, project: project?.name, noFile: noFile, unsaved: MakePieces.unsaved(version), alone: alone),
                 door: door, session: appModel.pageSessions.page("work-make/" + version.reference + "/" + version.version))
            .task(id: appModel.activeChatSessionId) { await findProject() }
    }

    private func findProject() async {
        let destination = MakeExportDestination.place(session: appModel.activeChatSessionId)
        let reply = try? await appModel.client.act(.exportMake(.init(reference: version.reference, version: version.version,
                                                                     destination: destination, operation: UUID())))
        guard !Task.isCancelled else { return }
        if case .makeExportChoice(let choice)? = reply { project = choice.directory } else { project = nil }
    }

    private var door: ClosureFaceDoor {
        let version = version
        return ClosureFaceDoor(open: { _ in }, waitingOn: "Make") { submission in
            do {
                if submission.checking {
                    guard submission.expectedCall.action != "makeVariations" else { return try await appModel.saidStands(submission.id) }
                    let read = try FaceActOutcome.reply(await appModel.client.act(.readWork(submission.id, saidIn: nil)))
                    return ["exportMake", "saveMakeAs"].contains(submission.expectedCall.action)
                        ? appModel.exportChecked(version.title, operation: submission.id, read) : read
                }
                switch submission.expectedCall.action {
                case "savePieceAgain":
                    MakePieces.saveAgain(version, appModel)
                    return .init(effects: .none, accepted: true)
                case "askMake":
                    try await MadeHand.ask(about: version, appModel)
                    return .init(effects: .none, accepted: true)
                case "copyMake":
                    await MadeHand.copy(version, appModel)
                    return .init(effects: .none, accepted: true)
                case "exportMake":
                    return try await save(try await MakePieces.standing(version), operation: submission.id)
                case "saveMakeAs":
                    return try await saveAs(try await MakePieces.standing(version), called: version.fileName, in: project, operation: submission.id)
                case "make_again": return try await makeAgain(alone: false, operation: submission.id)
                case "makeFromWords": return try await makeAgain(alone: true, operation: submission.id)
                case "makeVariations":
                    return await appModel.askForVariations(of: version, as: submission.id)
                default:
                    throw WireFailure(code: "make_action_unavailable", message: "I can't do that from this Make page.",
                                      cause: nil, effects: .none)
                }
            } catch { return .interrupted(error) }
        }
    }

    private func makeAgain(alone: Bool, operation: UUID) async throws -> FaceActOutcome {
        again(.began)
        do {
            var arguments: [String: PartFace.Value] = ["version": .string(version.version)]
            if alone { arguments["alone"] = .bool(true) }
            let reply = try await appModel.client.act(.deskCommand(.init(command: "make_again", handle: version.reference,
                                                                         arguments: arguments, operation: operation)))
            guard case .object(let fields) = try FaceWindowReply.value(reply), let landed = fields["version"]?.stringValue else {
                throw WireFailure(code: "make_again_unconfirmed", message: "I can't confirm which version came of it. Look at the newest one.",
                                  cause: nil, effects: .unknown)
            }
            again(.landed(landed))
            self.alone = false
            return .init(words: fields["words"]?.stringValue, effects: .known, accepted: true)
        } catch {
            again(.ended)
            if version.sources?.isEmpty == false { self.alone = true }
            throw error
        }
    }

    private func exported(_ version: FaceMakeVersion, to destination: MakeExportDestination, called place: String,
                          operation: UUID) async throws -> FaceActReply {
        try await appModel.exporting(version.title, to: place, operation: operation) {
            let reply = try await appModel.client.act(.exportMake(.init(reference: version.reference, version: version.version,
                destination: destination, operation: operation)))
            if case .makeExportChoice = reply { return reply }
            _ = try FaceWindowReply.committed(reply)
            return reply
        } ended: { reply in
            guard case .committed(let result) = reply else { return nil }
            return SystemToast(kind: .success, text: result.value.stringValue ?? "Saved.", autoDismissAfter: 5, id: operation)
        }
    }

    private func save(_ version: FaceMakeVersion, operation: UUID) async throws -> FaceActOutcome {
        let planned = try await exported(version, to: .project(session: appModel.activeChatSessionId),
                                         called: project?.name ?? "this conversation's project", operation: operation)
        guard case .makeExportChoice(let choice) = planned else { return .init(effects: .known, accepted: true) }
        return try await saveAs(version, called: choice.name, in: choice.directory, operation: operation)
    }

    private func saveAs(_ version: FaceMakeVersion, called name: String, in start: ResourceGrant?, operation: UUID) async throws -> FaceActOutcome {
        let directory: FaceResourceAccess.Opened?
        if let start { directory = try await FaceResourceAccess.resolve(start) } else { directory = nil }
        defer { if let directory, directory.scoped { directory.url.stopAccessingSecurityScopedResource() } }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let directory { panel.directoryURL = directory.url }
        let own = (name as NSString).pathExtension
        let formats = LeavingFormat.formats(type: version.type ?? own, picture: version.isPicture).map(\.rawValue).filter { $0 != own.lowercased() }
        panel.allowedContentTypes = ([own] + formats).compactMap { UTType(filenameExtension: $0) }
        panel.showsContentTypes = panel.allowedContentTypes.count > 1
        guard try await FaceNativePanel.choose(panel) == .OK, let url = panel.url else {
            return .init(words: "Nothing was saved.", effects: .none, accepted: true)
        }
        let folder = url.deletingLastPathComponent()
        let bookmark = try await FaceResourceAccess.bookmark(folder)
        let grant = ResourceGrant(id: UUID(), name: folder.lastPathComponent, bookmark: bookmark, writable: true)
        _ = try await exported(version, to: .chosen(directory: grant, name: url.lastPathComponent),
                               called: folder.lastPathComponent + "/" + url.lastPathComponent, operation: operation)
        return .init(effects: .known, accepted: true)
    }
}
