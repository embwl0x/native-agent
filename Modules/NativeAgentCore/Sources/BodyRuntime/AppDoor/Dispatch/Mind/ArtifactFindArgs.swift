import DeskCore
import Foundation
import UniformTypeIdentifiers
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ArtifactFindArgs.swift` | Declared arguments for `ArtifactFindArgs` |

struct ArtifactFindArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", "Filename or purpose. Optional with kind, by, thread or session.")
    static let sessionIDField = DoorFieldDescriptor.thing("session_id", ConversationEntry.self, "Optional exact conversation to search. When supplied, excludes shared Desk links.")
    static let limitField = DoorFieldDescriptor.int("limit", "Maximum artifact candidates, default 6, at most 12.")
    static let sessionOffsetField = DoorFieldDescriptor.int("session_offset", "Ranked match offset. Use next_session_offset.")
    static let currentField = DoorFieldDescriptor.bool("current", "Existing files newest first across sources. Full Mac.")
    static let types: [String: UTType] = ["picture": .image, "video": .movie, "sound": .audio, "app": .applicationBundle, "page": .html]
    static let kindField = DoorFieldDescriptor.choice("kind", types.keys.sorted(), "File kind.")
    static let byField = DoorFieldDescriptor.string("by", "Recorded source name, user, assistant or agent ID.")
    static let projectField = DoorFieldDescriptor.string("project", "Project name or absolute root.")
    static let sinceField = DoorFieldDescriptor.string("since", "From a local day, a length like 3h or an ISO time.")
    static let untilField = DoorFieldDescriptor.string("until", "Through local day or ISO time.")
    static let threadField = DoorFieldDescriptor.string("thread", "Only this Codex thread's changes. ID or latest.")
    static let sessionField = DoorFieldDescriptor.string("session", "Only this Claude Code session's changes. ID or latest.")
    static let cursorField = DoorFieldDescriptor.string("cursor", "Older changes in that thread or session.")
    static let doorFields = [queryField, sessionIDField, limitField, sessionOffsetField, currentField, kindField, byField,
        projectField, sinceField, untilField, threadField, sessionField, cursorField]
    let given: [String: JSONValue]
    let query: String
    let sessionID: String?
    let limit: Int?
    let sessionOffset: Int?

    let current: Bool
    let kind: UTType?
    let by: String?
    let project: String?
    let since: Date?
    let until: Date?
    let thread: String?
    let session: String?
    let cursor: String?

    func includes(_ path: String) -> Bool {
        guard let kind else { return true }
        return UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: kind) == true
    }

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        given = door.given
        query = try door.string(Self.queryField) ?? ""
        let live = try door.bool(Self.currentField)
        kind = try door.string(Self.kindField).flatMap { Self.types[$0] }
        by = try door.string(Self.byField)
        project = try door.string(Self.projectField)
        thread = try door.string(Self.threadField)
        session = try door.string(Self.sessionField)
        cursor = try door.string(Self.cursorField)
        let start = try door.string(Self.sinceField), end = try door.string(Self.untilField)
        since = start.flatMap { TraceFilters.time($0, end: false) }
        until = end.flatMap { TraceFilters.time($0, end: true) }
        sessionID = try door.thingID(Self.sessionIDField)
        limit = try door.int(Self.limitField)
        sessionOffset = try door.int(Self.sessionOffsetField)
        let external = thread != nil || session != nil
        let filtered = external || kind != nil || by != nil || project != nil || start != nil || end != nil
        current = live ?? filtered
        guard !(thread != nil && session != nil), cursor == nil || external, !external || sessionID == nil,
              live != false || !filtered, external || kind != nil || by != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              [by, project, thread, session, cursor].compactMap({ $0 }).allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw DoorDecodeError(path: door.path, accepted: "query, kind, by or one thread or session. Filters select current files")
        }
        guard (start == nil || since != nil), (end == nil || until != nil), (since ?? .distantPast) <= (until ?? .distantFuture) else {
            throw DoorDecodeError(path: door.path, accepted: "ordered local days or ISO times for since and until")
        }
    }
}
