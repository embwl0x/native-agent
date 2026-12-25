import Foundation
import UniformTypeIdentifiers
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
import MacNerves
// Blueprint: | `ToolDispatcher+CurrentArtifacts.swift` | One current file search from the established records and the admitted Spotlight and session readers |

extension ToolDispatcher {
    @concurrent func currentArtifacts(_ input: ArtifactFindArgs, query: String, conversation: String?, turn: Turn,
                                     invocation: ChatToolInvocation, surface: String) async throws -> JSONValue {
        guard Presences.shown(to: turn), !turn.fileAccessCeiling.workspace,
              try await fullMacToolAccess(turn: turn, surface: surface).fileOpsAllowed else {
            throw AutonomyGateError.toolDenied(reason: "I need a trusted turn with Full Mac file access to check current files.")
        }
        var result = ArtifactContext.Current(input: input, query: query, root: dataRoot, turn: turn)
        let topic: WorkContextQuery?
        if query.isEmpty && (input.thread != nil || input.session != nil) { topic = nil }
        else {
            do { topic = try WorkContextQuery.topics([query], dataRoot: dataRoot).first }
            catch { topic = nil; result.gaps.insert("topic index") }
        }
        if let project = input.project {
            let catalog = try await Projects.catalog(dataRoot: dataRoot, turn: turn, name: project, surface: surface)
            result.places = catalog.places
            result.gaps.formUnion(catalog.gaps)
            guard result.places.count == 1 else {
                throw JobRefusal("I found \(result.places.count) projects with that name. Check git.summary and use an exact root.")
            }
        }
        if let id = input.thread ?? input.session {
            let provider = input.thread == nil ? "claude" : "codex"
            let key = input.thread == nil ? "session" : "thread"
            var target = id
            if id == "latest" {
                guard input.cursor == nil else { throw JobRefusal("Use the returned session or thread ID with cursor.") }
                let list = try await artifactRead(provider + ".sessions", ["limit": .int(1)], turn: turn, invocation: invocation)
                guard let first = JSONValue.objectArray(list["sessions"]).first?[key]?.nonblankString else {
                    throw JobRefusal("I couldn't identify a session from \(provider).sessions.")
                }
                if list["status"] == .string("partial") { result.gaps.insert("session list") }
                target = first
            }
            var args: [String: JSONValue] = [key: .string(target)]
            args["cursor"] = input.cursor.map(JSONValue.string)
            var reading = turn.with(\.reach, .code(room: Reach.script))
            reading[SessionStory.FileChanges.self] = true
            let story = try await artifactRead(provider + ".read", args, turn: reading, invocation: invocation)
            try result.changes(story, topic: topic)
            return try result.answer()
        }
        if let topic {
            do {
                let (records, coverage) = try await artifactRecords(input, query: query, session: conversation, turn: turn, topic: topic)
                result.records(records)
                if !coverage.completeInDeclaredScope { result.gaps.insert("conversation or Desk records") }
            } catch { result.gaps.insert("conversation records") }
        }
        try Task.checkCancellation()
        if conversation != nil { return try result.answer() }
        if input.project == nil {
            do {
                let known = try await Projects.roots(dataRoot: dataRoot, turn: turn, surface: surface)
                result.places = known.places
                result.gaps.formUnion(known.gaps)
            } catch { result.gaps.insert("project folders") }
        }
        for place in result.places where result.matches(place.name, topic) {
            result.files.append(.init(path: place.path, source: "project activity", by: place.by,
                                      at: NativeTimestampFormat.fractionalZulu(place.lastWorked)))
        }
        do { try result.jobs(jobStore.jobs(), topic: topic) }
        catch { result.gaps.insert("job deliverables") }
        try Task.checkCancellation()
        do { try result.made() }
        catch { result.gaps.insert("Make") }
        try Task.checkCancellation()
        if input.by == nil {
            do {
                if try await macIntegrationPermissionStore.allows(MacIntegrationID.spotlight, mode: .read) {
                    let words = query.split(whereSeparator: \.isWhitespace).map {
                        String($0).filter { !"\"*?\\".contains($0) }
                    }.filter { !$0.isEmpty }
                    var terms = words.map { "kMDItemFSName == \"*\($0)*\"cd" }
                    if let kind = input.kind { terms.append("kMDItemContentTypeTree == \"\(kind.identifier)\"") }
                    guard !terms.isEmpty else { throw JobRefusal("I need a name to search Spotlight.") }
                    let predicate = terms.joined(separator: " && ")
                    let reply = try await artifactRead("files.spotlight", ["query": .string(predicate)],
                                                       turn: turn.with(\.reach, .code(room: Reach.script)), invocation: invocation)
                    if reply["partial"] == .bool(true) || reply["files"]?.arrayValue == nil { result.gaps.insert("Spotlight results") }
                    for file in JSONValue.objectArray(reply["files"]) {
                        guard let path = file["path"]?.nonblankString else { continue }
                        result.files.append(.init(path: path, source: "Spotlight", at: file["modified_at"]?.nonblankString))
                    }
                } else { result.gaps.insert("Spotlight Read off") }
            } catch { result.gaps.insert("Spotlight") }
        }
        try Task.checkCancellation()
        return try result.answer()
    }

    private func artifactRead(_ action: String, _ args: [String: JSONValue], turn: Turn, invocation: ChatToolInvocation) async throws -> [String: JSONValue] {
        guard let door = invocation.appDoor else { throw JobRefusal("I can't reach \(action) here.") }
        let receipt = try await door.perform("app", ["action": .string(action), "args": .object(args)], turn, invocation)
        try Task.checkCancellation()
        let result = CanonicalToolNameDispatcher.actionResult(receipt, action: action)
        guard let fields = result.objectValue, let status = fields["status"]?.stringValue, ["ok", "completed", "partial"].contains(status) else {
            throw JobRefusal(ToolResult(result).failure ?? "I couldn't complete \(action).")
        }
        return fields
    }
}
