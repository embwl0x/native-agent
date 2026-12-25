import ApplicationServices
import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacSavedFile.swift` | One save, aimed before the press and judged the same on the menu, a button or the pointer: where it goes (a save panel's folder and name, or the document the window names), admitted by the policy file reads keep, and that file's identity before against after; a new sheet is waiting, and anything else is unproven with what is missing |

struct MacSavedFile: Sendable {
    struct Seen: Sendable {
        let file: URL?
        let verdict: MacActClosedLoop.ActClassification

        var requestedFolder: URL?
        var written: Bool { file != nil && (verdict.status == "acted" && verdict.reason == nil || verdict.reason == "save_folder_mismatch") }
        var endsObservation: Bool { written || verdict.status == "acted" }
        var saved: SavedFile {
            SavedFile(path: file.flatMap { MacActClosedLoop.receiptText($0.path) }, written: written,
                requestedFolder: requestedFolder.flatMap { MacActClosedLoop.receiptText($0.path) },
                folderMatches: requestedFolder.map { _ in verdict.reason != "save_folder_mismatch" })
        }
        var receipt: JSONValue {
            let saved = saved
            var fields: [String: JSONValue] = ["path": saved.path.map(JSONValue.string) ?? .null, "written": .bool(written)]
            fields["requested_folder"] = saved.requestedFolder.map(JSONValue.string)
            fields["folder_matches"] = saved.folderMatches.map(JSONValue.bool)
            return .object(fields)
        }
    }

    private struct Entry: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int
        var writtenAt: Date { Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1_000_000_000) }
    }
    private enum Print: Equatable {
        case unnamed, refused, missing, irregular, unread
        case file(Entry)

        var isKnown: Bool {
            switch self {
            case .missing, .file: true
            case .unnamed, .refused, .irregular, .unread: false
            }
        }
    }
    private struct Surroundings {
        var document: URL?
        var edited: Bool?
        var sheets: [MacAXNativeElementIdentity]?
        var windows: [MacAXNativeElementIdentity]?
    }

    static let unprovenReason = "save_unproven"
    static let waitingReason = "save_waiting"

    private let window: MacAXNativeElementIdentity?
    private let panel: MacFilePanel?
    private let pid: Int32
    private let turn: Turn
    private let requestedFolder: URL?
    private let destination: URL?
    private let before: Print
    private let around: Surroundings
    private let aimedAt: Date

    static func aim(window: MacAXNativeElementIdentity?, panel: MacFilePanel?, pid: Int32, turn: Turn, context: MacOperationContext) async -> MacSavedFile {
        let window = panel == nil ? window : panel?.owner
        let around = surroundings(window, panel: panel, pid: pid, context: context)
        let destination = (panel == nil ? around.document : panel?.destination).map { NativeAgentWorkspaceRoot.canonicalFileURL($0) }
        let before = await print(destination, turn: turn, context: context)
        return MacSavedFile(window: window, panel: panel, pid: pid, turn: turn, requestedFolder: panel?.requestedFolder, destination: destination, before: before, around: around, aimedAt: Date())
    }

    func seen(context: MacOperationContext) async -> Seen {
        let now = Self.surroundings(window, panel: panel, pid: pid, context: context)
        let after = await Self.print(destination, turn: turn, context: context)
        if let document = now.document, document != around.document, isThisSave(document) {
            let file = NativeAgentWorkspaceRoot.canonicalFileURL(document)
            if case .file(let entry) = await Self.print(file, turn: turn, context: context),
               entry.writtenAt >= aimedAt, entry.writtenAt <= Date() { return written(file, context: context) }
        }
        if let destination, case .file = after, after != before, before.isKnown { return written(destination, context: context) }
        if waits(now, context: context) {
            return Seen(file: destination, verdict: .init(status: "acted", reason: Self.waitingReason,
                note: "The app opened a sheet and waits for an answer to it, so nothing is known to be saved yet.", observedOnly: true))
        }
        let edits = around.edited == true && now.edited == false ? "The document window no longer marks unsaved changes. " : ""
        return Seen(file: destination, verdict: .init(status: "acted_unobserved", reason: Self.unprovenReason,
            note: edits + missing(after)))
    }

    private func written(_ file: URL, context: MacOperationContext) -> Seen {
        if let window, let bound = context.actWindow, bound.nativeWindow == window, bound.document == nil {
            context.seat?.savedAs = file
        }
        if let requestedFolder { panel?.settled(requestedFolder) }
        if let requestedFolder, !MacFilePanel.shows(file.deletingLastPathComponent(), asked: requestedFolder) {
            return Seen(file: file, verdict: .init(status: "acted_mismatch", reason: "save_folder_mismatch",
                note: "I saved to \(Self.shown(file)). The requested folder was \(Self.shown(requestedFolder))."), requestedFolder: requestedFolder)
        }
        return Seen(file: file, verdict: .init(status: "acted", note: "The file is there: \(Self.shown(file)), written by this save."), requestedFolder: requestedFolder)
    }

    private func isThisSave(_ document: URL) -> Bool {
        guard let panel else { return around.document == nil }
        guard let name = panel.name,
              requestedFolder != nil || panel.folder.map({ MacFilePanel.shows(document.deletingLastPathComponent(), asked: $0) }) != false else { return false }
        return [document.lastPathComponent, document.deletingPathExtension().lastPathComponent].contains(name)
    }

    private func waits(_ now: Surroundings, context: MacOperationContext) -> Bool {
        if let sheets = around.sheets, let after = now.sheets, after.contains(where: { !sheets.contains($0) }) { return true }
        guard panel == nil, let windows = around.windows, let after = now.windows else { return false }
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            after.contains { !windows.contains($0) && MacFilePanel.saves($0.element, context: context) == true }
        }
    }

    private func missing(_ after: Print) -> String {
        guard let destination else {
            return panel == nil ? "The app names no file for this window, so I can't say whether or where one was saved."
                : "The panel's folder and file name could not both be read, so I can't say whether or where this was saved."
        }
        let file = Self.shown(destination)
        switch after {
        case .file(let entry) where after == before:
            return "\(file) reads as it did before this press, last written at \(NativeTimestampFormat.plainZulu(entry.writtenAt))."
        case .file, .unread, .unnamed: return "\(file) could not be read both before and after this press, so it is not known to be saved."
        case .refused: return "\(file) is outside what I may read, so I can't check whether it was saved."
        case .missing: return "There is no file at \(file), so it is not known to be saved."
        case .irregular: return "What is at \(file) is not a single regular file, so I can't check whether it was saved."
        }
    }

    private static func surroundings(_ window: MacAXNativeElementIdentity?, panel: MacFilePanel?, pid: Int32,
                                     context: MacOperationContext) -> Surroundings {
        let context = context.with(\.evidence, nil)
        return MacAXExecutionLane.sync {
            var around = Surroundings()
            around.document = window.flatMap { try? MacAXWindowIdentity.file(of: $0.element, context: context) }
            around.edited = window.flatMap { MacWindowThing.marksEdits($0.element, context: context) }
            let owners = [window, panel?.element].compactMap { $0 }.map { MacWindowSurface.sheets(on: $0.element, context) }
            around.sheets = owners.contains { $0 == nil } ? nil : owners.compactMap { $0 }.flatMap { $0 }
            around.windows = panel == nil ? MacWindowSurface.listed(pid, context) : nil
            return around
        }
    }

    private static func print(_ file: URL?, turn: Turn, context: MacOperationContext) async -> Print {
        guard let file else { return .unnamed }
        guard await SecurityCenter.readRefusal(file, dataRoot: context.dataRoot, turn: turn) == nil else { return .refused }
        var info = stat()
        guard unsafe lstat(file.path, &info) == 0 else { return [ENOENT, ENOTDIR].contains(errno) ? .missing : .unread }
        guard info.st_mode & S_IFMT == S_IFREG else { return .irregular }
        return .file(Entry(device: info.st_dev, inode: info.st_ino, size: info.st_size,
            seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec))
    }

    private static func shown(_ file: URL) -> String { MacActClosedLoop.receiptText(file.path) ?? "[redacted]" }
}
