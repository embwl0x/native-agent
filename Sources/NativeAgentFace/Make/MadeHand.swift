import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `MadeHand.swift` | `MadeHand`: what a hand does with a made version where it hangs or stands open: its file under the piece's own name, a film of places as the one video they make, asked of the body each time it is dragged or copied; the one copy, wherever it is pressed, which waits for an edit being saved, puts on the clipboard only what is ready and says in one notice what became of it; a drag that has no file to give says why; the piece taken as what the next words are about, with the cell or card pointed at; and the press that opens it from anywhere, in the window or the HUD, its small picture flying there unless it already stands (`MadeFlight`) |

@MainActor
enum MadeHand {
    static func file(_ version: FaceMakeVersion, client: any FaceClient) async throws -> URL {
        let made = try await MadePictures.granted(version, client: client)
        if version.isReel { return try await ReelTakes.opened(made).film(called: version.fileName) }
        return try await named(made.resources[0], version)
    }

    @concurrent private static func named(_ grant: ResourceGrant, _ version: FaceMakeVersion) async throws -> URL {
        let opened = try await FaceResourceAccess.resolve(grant)
        defer { if opened.scoped { opened.url.stopAccessingSecurityScopedResource() } }
        return try ThingOpening.copy(of: opened.url, called: version.fileName)
    }

    static func dragged(_ version: FaceMakeVersion, _ appModel: AppModel) async -> URL? {
        do {
            let file = try await Self.file(try await MakePieces.standing(version), client: appModel.client)
            if version.isReel, NSEvent.pressedMouseButtons & 1 == 0 {
                appModel.systemToasts.push(SystemToast(kind: .success, text: "I wrote " + named(version) + " as one film. Drag it out now."))
            }
            return file
        } catch is CancellationError { return nil } catch {
            if !Task.isCancelled { appModel.systemToasts.push(error: "I couldn't drag " + named(version) + " out: " + error.localizedDescription) }
            return nil
        }
    }

    @discardableResult static func copy(_ version: FaceMakeVersion, _ appModel: AppModel) async -> Bool {
        do {
            let standing = try await MakePieces.standing(version)
            let file = try await Self.file(standing, client: appModel.client)
            let item = NSPasteboardItem()
            item.setString(file.absoluteString, forType: .fileURL)
            var objects: [NSPasteboardWriting] = [item]
            if let delimiter = standing.type.flatMap(SheetTable.delimiter(type:)) {
                let words = try await tabbed(file, delimiter: delimiter)
                item.setString(words, forType: .string)
                item.setString(words, forType: .tabularText)
            } else if standing.isPicture, let image = NSImage(contentsOf: file) { objects.insert(image, at: 0) }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.writeObjects(objects) else {
                throw PartCallError(code: "clipboard_unavailable", message: "The Mac clipboard did not accept it.")
            }
            tell("copied", standing.reference, version: standing.version, appModel)
            appModel.systemToasts.push(SystemToast(kind: .success, text: "Copied " + named(standing) + "."))
            return true
        } catch {
            appModel.systemToasts.push(error: "I didn't copy " + named(version) + ". " + error.localizedDescription)
            return false
        }
    }

    static func tell(_ act: String, _ reference: String, version: String?, _ appModel: AppModel) {
        var arguments: [String: PartFace.Value] = ["act": .string(act)]
        arguments["version"] = version.map(PartFace.Value.string)
        let command = DeskCommandRequest(command: "piece_landed", handle: reference, arguments: arguments)
        Task { _ = try? await appModel.client.act(.deskCommand(command)) }
    }

    private static func named(_ version: FaceMakeVersion) -> String { "\u{201C}" + version.title + "\u{201D}" }

    @concurrent private static func tabbed(_ file: URL, delimiter: Unicode.Scalar) async throws -> String {
        let table = SheetTable(try String(contentsOf: file, encoding: .utf8), delimiter: delimiter)
        if delimiter == "\t" { return table.text }
        return table.rows.map { row in
            row.fields.map { field in
                field.value.unicodeScalars.contains(where: { "\t\n\r\"".unicodeScalars.contains($0) })
                    ? "\"" + field.value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field.value
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func ask(about version: FaceMakeVersion, _ appModel: AppModel) async throws {
        let standing = try await MakePieces.standing(version)
        var held = InHand.made(standing)
        if let pointed = MakePieces.pointed(version) {
            held.line = pointed.place + " in " + version.title
            held.words = pointed.words
        }
        appModel.bringTyping(with: held)
    }

    static func show(_ reference: String?, version: String?, flying flight: MadeFlight? = nil, origin: InHand? = nil, _ appModel: AppModel) {
        WorkPaneState.shared.madeOrigin = origin
        if let reference, WorkPaneState.shared.selectedMakeVersions[reference] != version { WorkPaneState.shared.selectedMakeVersions[reference] = version }
        let hud = HUDController.shared, work = WorkPaneState.shared, tab = WorkPaneTab.make(ref: reference)
        let advanced = appModel.facePreference(SimpleViewMode.key, as: String.self) == SimpleViewMode.advanced
        let stands = hud.isOn ? hud.panels[.work] != nil && hud.work == tab : advanced && work.isOpen && work.tab == tab
        MadeFlight.waiting = stands ? nil : flight
        if hud.isOn { return hud.showWork(tab) }
        if advanced {
            work.userShow(tab)
            if ApplicationLifetime.shared.chatIsVisible != true {
                MacFaceLinks.show(.init(page: "chat", item: nil, session: appModel.activeChatSessionId, message: nil))
            }
            return
        }
        work.askedOnDesk = reference
        MacFaceLinks.show(.init(page: "desk", item: nil, session: nil, message: nil))
    }
}

struct MadeMenu: ViewModifier {
    let version: FaceMakeVersion
    let open: () -> Void
    @Environment(AppModel.self) private var appModel

    func body(content: Content) -> some View {
        content.contextMenu { actions }.accessibilityActions { actions }
    }

    @ViewBuilder private var actions: some View {
        Button("Ask about this") {
            Task {
                do { try await MadeHand.ask(about: version, appModel) }
                catch { appModel.systemToasts.push(error: error.localizedDescription) }
            }
        }
        Divider()
        Button("Look") { open() }
        Button("Copy") { Task { await MadeHand.copy(version, appModel) } }
    }
}
