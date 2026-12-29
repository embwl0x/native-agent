import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
import SenseCore
import MacNerves
// Blueprint: | `ArtifactContext+Current.swift` | Existing paths by source and time, checked against the Mac and joined to known projects, Make versions and session changes |

extension ArtifactContext {
    struct Current {
        typealias File = CurrentArtifacts.File
        let input: ArtifactFindArgs
        let query: String
        let root: URL
        let turn: Turn
        var places: [Projects.Place] = []
        var gaps = Set<String>()
        var files: [File] = []
        var thread: String?
        var session: String?
        var cursor: String?

        func matches(_ name: String, _ topic: WorkContextQuery?) -> Bool {
            query.isEmpty || name.localizedCaseInsensitiveContains(query) || (topic?.score(name) ?? 0) > 0
        }

        mutating func records(_ records: [Candidate]) {
            for record in records {
                let value = record.value
                guard let path = value.recordedLocator, path.hasPrefix("/") else { continue }
                let message = value.sourceMessage
                let author = message?.author == ChatHistorySearchRow.ownerAuthor ? "user" : message?.author
                let by = message?.agent ?? message?.agentID ?? author ?? message?.role
                var file = File(path: path, source: value.source, by: by, at: value.recordedAt)
                file.agentID = message?.agentID
                file.messageID = message?.messageID
                file.sessionID = message?.sessionID
                file.deskHandle = value.deskHandle
                file.untrustedRemoteData = message?.untrustedRemoteData
                files.append(file)
            }
        }

        mutating func made() throws {
            let studio = MakeStudio(dataRoot: root)
            let until = input.until.map { Date(timeIntervalSinceReferenceDate: $0.timeIntervalSinceReferenceDate.nextUp) }
            let result = try studio.matches(query, kind: nil, since: input.since, until: until) { url, version in
                guard input.includes(url.path) else { return false }
                guard let by = input.by else { return true }
                return [version.madeBy, version.peerID].contains { $0?.localizedCaseInsensitiveContains(by) == true }
            }
            if !result.unread.isEmpty { gaps.insert("Make metadata") }
            for match in result.matches {
                try Task.checkCancellation()
                let version = match.version, ref = match.meta.ref
                let url = studio.url(ref, version)
                var file = File(path: url.path, source: "Make", by: version.madeBy ?? version.peerID, at: version.created)
                file.agentID = version.peerID
                file.name = version.filename
                file.ref = ref
                file.version = version.n
                file.job = version.jobID
                if let peer = version.peerID {
                    file.untrustedRemoteData = ToolDispatcher.heardFrom("peer:" + peer, words: file.path, dataRoot: root).untrustedRemoteData
                }
                files.append(file)
            }
        }

        mutating func jobs(_ jobs: [AgentJob], topic: WorkContextQuery?) throws {
            for job in jobs {
                try Task.checkCancellation()
                for item in job.deliverables where item.refusal == nil {
                    let name = (item.path as NSString).lastPathComponent
                    guard matches(name, topic) || matches(job.brief, topic) else { continue }
                    var file = File(path: item.path, source: "job", by: job.name)
                    file.at = NativeTimestampFormat.fractionalZulu(job.endedAt ?? job.updatedAt)
                    file.agentID = job.agent
                    file.job = job.id
                    if !job.isOwn {
                        file.untrustedRemoteData = ToolDispatcher.heardFrom(job.agent, words: file.path, dataRoot: root).untrustedRemoteData
                    }
                    files.append(file)
                }
            }
        }

        mutating func changes(_ story: [String: JSONValue], topic: WorkContextQuery?) throws {
            let codex = input.thread != nil
            thread = story["thread"]?.nonblankString
            session = story["session"]?.nonblankString
            cursor = story["next_cursor"]?.nonblankString
            if story["status"] == .string("partial") || story["clipped"] == .bool(true) { gaps.insert("session changes") }
            guard story["exchanges"]?.arrayValue != nil, (codex ? thread : session) != nil else {
                throw JobRefusal("I couldn't read the session changes.")
            }
            let folder = story["folder"]?.nonblankString
            for row in JSONValue.objectArray(story["exchanges"]) {
                try Task.checkCancellation()
                for value in row["changed"]?.objectValue?["files"]?.arrayValue ?? [] {
                    guard let path = value.stringValue, matches(path.replacingOccurrences(of: "/", with: " "), topic) else { continue }
                    let absolute: String
                    if path.hasPrefix("/") { absolute = path }
                    else if let folder, folder.hasPrefix("/"), folder.utf8.count < 1_440, !path.hasPrefix("~") {
                        absolute = (folder as NSString).appendingPathComponent(path)
                    } else { gaps.insert("session folder"); continue }
                    files.append(File(path: absolute, source: "session change", by: codex ? "Codex" : "Claude Code",
                        agentID: story["agent"]?.nonblankString, at: row["at"]?.nonblankString,
                        untrustedRemoteData: story["untrusted_remote_data"]?.boolValue))
                }
            }
        }

        func answer() throws -> JSONValue {
            var records: [String: (Date, File)] = [:], gaps = self.gaps
            let sortedPlaces = places.sorted { $0.path.count > $1.path.count }
            for var file in files {
                try Task.checkCancellation()
                if let by = input.by, ![file.by, file.agentID].contains(where: { $0?.localizedCaseInsensitiveContains(by) == true }) { continue }
                guard input.includes(file.path) else { continue }
                let recorded = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(file.at)
                if let start = input.since, recorded.map({ $0 >= start }) != true { continue }
                if let end = input.until, recorded.map({ $0 <= end }) != true { continue }
                guard file.path.hasPrefix("/"), !file.path.utf8.contains(0), ChatSecretRedactor.redactText(file.path) == file.path else { continue }
                let url = URL(fileURLWithPath: file.path, isDirectory: false).standardizedFileURL
                let place = sortedPlaces.first { $0.contains(url.path) }
                if input.project != nil, place == nil { continue }
                let date = recorded ?? .distantPast
                file.path = url.path
                file.project = place?.name
                if let known = records[url.path] {
                    let newer = file.source != "Spotlight" && (known.1.source == "Spotlight" || date > known.0)
                    let other = newer ? known.1 : file
                    if !newer { file = known.1 }
                    if file.ref == nil, let ref = other.ref {
                        file.ref = ref
                        file.version = other.version
                        file.name = other.name
                        file.madeBy = other.by
                        file.job = file.job ?? other.job
                    }
                    if other.untrustedRemoteData == true { file.untrustedRemoteData = true }
                    records[url.path] = (newer ? date : known.0, file)
                } else { records[url.path] = (date, file) }
            }
            var found: [(Date, File)] = [], missing = 0
            for (date, entry) in records.values {
                try Task.checkCancellation()
                var file = entry
                let url = URL(fileURLWithPath: file.path, isDirectory: false)
                do {
                    guard try Projects.allowed(url, dataRoot: root, turn: turn) else { continue }
                    guard let info = try VerifiedPath.entryMetadata(url) else { missing += 1; continue }
                    let kind = info.st_mode & S_IFMT
                    guard kind == S_IFREG || kind == S_IFDIR else { continue }
                    let modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
                    let stamp = NativeTimestampFormat.plainZulu(modified)
                    if file.at != stamp { file.modifiedAt = stamp }
                    if kind == S_IFDIR { file.isDirectory = true }
                    found.append((date, file))
                } catch { gaps.insert("path metadata") }
            }
            let sorted = found.sorted { $0.0 == $1.0 ? $0.1.path < $1.1.path : $0.0 > $1.0 }
            let start = max(0, input.sessionOffset ?? 0)
            let page = sorted.dropFirst(start).prefix(turn.reach.ranked(input.limit, usual: 6, most: 12)).map { $0.1 }
            let end = start + page.count
            var next = end < sorted.count || cursor != nil ? input.given : nil
            next?["session_offset"] = end < sorted.count ? .int(Int64(end)) : nil
            if end >= sorted.count, let cursor { next?["cursor"] = .string(cursor) }
            if let thread { next?["thread"] = .string(thread) }
            if let session { next?["session"] = .string(session) }
            let result = CurrentArtifacts(files: page, total: sorted.count, next: next,
                thread: thread, session: session, gaps: gaps.isEmpty ? nil : gaps.sorted(),
                unavailablePaths: missing == 0 ? nil : missing)
            guard !turn.untrustedSteering else { throw ToolDispatcher.chatHistoryPrivacyRefusal }
            return NativeAppSecretRedactor.redactValue(try result.answer(status: gaps.isEmpty && cursor == nil ? "ok" : "partial"))
        }
    }
}
