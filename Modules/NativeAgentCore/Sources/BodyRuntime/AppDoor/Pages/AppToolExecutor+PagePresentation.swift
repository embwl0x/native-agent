import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+PagePresentation.swift` | Present held pages and their read evidence |

extension AppToolExecutor {
    @MainActor public static func doorPageRead(_ page: QuietToolPage, access: DoorPageAccess) -> [JSONValue] {
        func section(_ heading: String, _ lines: [String]) -> JSONValue {
            .object(["heading": .string(heading), "lines": .array(lines.map(JSONValue.string))])
        }
        let content = [section(page.title, [page.summary])]
        guard case .trust(let trust) = access else { return content }
        guard let snapshot = trust else { return content + [section("Access in Trust", ["Trust has not published its page."])] }
        let rows = ((snapshot.levers ?? []) + (snapshot.drawnFace?.sections ?? [])).flatMap(\.rows).filter { $0.id == "integration." + page.id }
        func lines(_ words: String) -> [String] { words.components(separatedBy: "\n").filter { !$0.isEmpty } }
        if snapshot.drawnFace == nil, rows.isEmpty {
            return content + [section("Access in Trust", lines(snapshot.text(title: "Trust", door: true)))]
        }
        guard !rows.isEmpty else { return content + [section("Access in Trust", ["Trust draws no switch for \(page.title)."])] }
        return content + [section("Access in Trust", lines(PartFace(sections: [.init(id: "access", rows: rows)]).text(door: true)))]
    }

    public static func pageScreenshotResult(
        page: QuietToolPage, tabKey: String, dataRoot: URL,
        rendered: (data: Data, width: Int, height: Int), open: (item: String, selected: String)?, imageSink: LocalToolImage.Sink?
    ) -> JSONValue {
        let folder = dataRoot
            .appendingPathComponent("diagnostics/page_shots", isDirectory: true)
        let stamp = NativeTimestampFormat.compact(Date(), in: .current)
        let file = folder.appendingPathComponent("\(page.id)\(tabKey.isEmpty ? "" : "-" + tabKey)-\(stamp)-\(UUID().uuidString.lowercased()).png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try rendered.data.write(to: file, options: .atomic)
        } catch {
            var failure = Self.ownedFailure(error, code: "page_image_save_failed", owner: file.path,
                instruction: "Inspect the output directory and reported storage error; rendering succeeded, but saving was not verified.",
                next: ["action": .string("files.list"), "args": .object(["path": .string(folder.path)])], effects: .unknown).objectValue ?? [:]
            failure["attempted_path"] = .string(file.path)
            return .object(failure)
        }
        do {
            try prunePageShots(in: folder, preserving: file)
        } catch {
            return AppToolExecutor.failure("page_image_retention_failed", "The PNG was saved, but retention failed: \(error.localizedDescription)",
                extra: ["path": .string(file.path), "effects": .string("occurred"), "remedy": .object(["kind": .string("inspect"),
                    "instruction": .string("Use the saved PNG; delivery was not attempted. Inspect the reported retention error before another screenshot."),
                    "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("files.read"),
                        "args": .object(["path": .string(file.path)])])])])])
        }
        if imageSink == nil {
            return told(PageShot(path: file.path, page: page.id, title: page.title, width: rendered.width, height: rendered.height,
                name: nil, imagePixels: false, item: open?.item, selected: open?.selected,
                note: "An offscreen drawing saved as a PNG; this call has no turn to show pixels in."))
        }
        guard case .object(var delivery) = LocalToolImage.deliver(rendered.data, name: page.id, sink: imageSink) else {
            return AppToolExecutor.failure("page_image_delivery_failed", "The PNG was saved; delivery to the model was not verified.",
                extra: ["path": .string(file.path), "effects": .string("occurred"), "remedy": .object(["kind": .string("inspect"),
                    "instruction": .string("Read the saved PNG; do not render another copy to recover delivery."),
                    "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("files.read"),
                        "args": .object(["path": .string(file.path)])])])])])
        }
        if !ChatToolOutcome.outputLooksSuccessful(.object(delivery)) {
            delivery["reason"] = .string("page_image_delivery_failed")
            delivery["effects"] = .string("occurred")
            delivery["remedy"] = Repair.reconcile(instruction: "Read the saved PNG; resolve the reported delivery cause before sending pixels again.",
                nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("files.read"),
                    "args": .object(["path": .string(file.path)])])]))
            delivery["path"] = .string(file.path)
            return .object(delivery)
        }
        let description = open.map { "An offscreen drawing of the Desk with \($0.item) open. The app stayed in place." }
            ?? "An offscreen drawing of this page. The app stayed in place and nothing on screen changed."
        return told(PageShot(path: file.path, page: page.id, title: page.title,
            width: delivery["width"]?.integerValue.flatMap(Int.init(exactly:)) ?? rendered.width,
            height: delivery["height"]?.integerValue.flatMap(Int.init(exactly:)) ?? rendered.height,
            name: delivery["name"]?.stringValue, imagePixels: delivery["image_pixels"] == .bool(true),
            item: open?.item, selected: open?.selected,
            note: delivery["note"]?.stringValue.map { description + " " + $0 } ?? description))
    }

    private static func told(_ shot: PageShot) -> JSONValue {
        do { return try shot.answer(status: "ok") }
        catch { return failure("page_image_unread", error.localizedDescription, extra: ["path": .string(shot.path), "effects": .string("occurred")]) }
    }

    private static func prunePageShots(in folder: URL, preserving current: URL, now: Date = Date()) throws {
        let files = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension == "png" }
        var captures: [(url: URL, bytes: Int, modified: Date)] = []
        for file in files {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let bytes = values.fileSize, let modified = values.contentModificationDate else { continue }
            captures.append((file, bytes, modified))
        }
        captures.sort {
            $0.modified == $1.modified ? $0.url.lastPathComponent < $1.url.lastPathComponent : $0.modified < $1.modified
        }
        var count = captures.count
        var bytes = captures.reduce(0) { $0 + $1.bytes }
        let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
        for capture in captures where capture.url != current {
            guard capture.modified < cutoff || count > 64 || bytes > 64 * 1024 * 1024 else { continue }
            try FileManager.default.removeItem(at: capture.url)
            count -= 1
            bytes -= capture.bytes
        }
    }

    @MainActor public static func agentViewRead(
        input: [String: JSONValue], rooms: [String], activeSessionID: String,
        paneText: (String, String) async -> String
    ) async -> JSONValue {
        let tabs = JSONValue.array(rooms.map { .string($0) })
        let room = JSONValue.trimmedStringOrEmpty(input["room"]).lowercased()
        guard !room.isEmpty else {
            return AppToolExecutor.pageReadResult(page: "agent_view", fields: ["status": .string("ok"), "title": .string("Agent view"), "tabs": tabs])
        }
        guard rooms.contains(room) else {
            return AppToolExecutor.doorRefusal("unknown_room", "The Agent view has no tab called that.",
                remedy: "read_tabs", "Read the available tabs, then pass one as item on agent_view.",
                next: ["page": .string("agent_view")], extra: ["requested": .string(room), "tabs": tabs])
        }
        let named = JSONValue.trimmedStringOrEmpty(input["session_id"])
        let scope = named.isEmpty ? activeSessionID : named
        return AppToolExecutor.pageReadResult(page: "agent_view", fields: [
            "status": .string("ok"), "title": .string("Agent view"), "room": .string(room), "session_id": .string(scope),
            "content": .string(await paneText(room, scope)),
        ])
    }

    @MainActor public static func contextReceiptRead(
        input: [String: JSONValue], activeSessionID: String,
        read: (String) async -> ComposerContextReceiptState
    ) async -> JSONValue {
        let sessionId = [JSONValue.trimmedStringOrEmpty(input["session_id"]), JSONValue.trimmedStringOrEmpty(input["__session_id"])]
            .first { !$0.isEmpty } ?? activeSessionID
        let reading = await read(sessionId)
        let lines = ComposerContextReceiptPresentation.lines(reading)
        let status = switch reading {
        case .unavailable: "unavailable"
        case .waiting: "waiting"
        case .noTurn, .outsideSearch, .receipt: "ok"
        }
        return AppToolExecutor.pageReadResult(page: "context", fields: [
            "status": .string(status),
            "title": .string("Context"),
            "session_id": .string(sessionId),
            "content": .array(lines.map { .string($0.label) }),
            "rows": .array(lines.map { .object(["id": .string($0.id), "label": .string($0.label)]) }),
        ])
    }

}

struct PageShot: DoorAnswer {
    let path: String
    let page: String
    let title: String
    let width: Int
    let height: Int
    let name: String?
    let imagePixels: Bool
    let item: String?
    let selected: String?
    let note: String
}
