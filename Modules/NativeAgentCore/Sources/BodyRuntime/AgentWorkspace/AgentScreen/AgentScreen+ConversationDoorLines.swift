import Darwin
import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `AgentScreen+ConversationDoorLines.swift` | Read indexed transcript doors and group exact exchanges |

extension AgentScreen {
    struct DoorLine: Sendable {
        var id: String = ""
        var run: String? = nil
        let session: String
        var at: Date
        let door: String, text: String
        var reply: String?
        var stamp: TranscriptRowStamp
        var agent: String? { stamp.source }
        var byPerson = false
        var active: Date
    }

    static let ownDoor = "my own work"

    static let userDoors = ["chat": "Mac chat", "telegram": "Telegram", "ios": "iPhone", "slack": "Slack"]

    package static func door(_ surface: String) -> String? {
        userDoors[surface.lowercased()] ?? (surface.hasSuffix("-bridge") ? "bridge" : nil)
    }

    private static func doorLines(dataRoot: URL, now: Date, since: Date) throws -> (lines: [DoorLine], failures: [String]) {
        let dirURL = dataRoot.appendingPathComponent("chat/messages", isDirectory: true)
        let dir = dirURL.path
        let sessions = try SessionConversation(dataRoot: dataRoot)
        let names = try DoorIndex.shared.jsonlNames(in: dirURL)
        let helpers = Set(names.filter { sessions.isHelper(String($0.dropLast(6))) }).union([Attention.stream + ".jsonl"])
        var failures: [String] = []
        let files = names.filter { !helpers.contains($0) }
            .compactMap { name -> (path: String, at: Int)? in
                var info = stat()
                guard unsafe lstat(dir + "/" + name, &info) == 0 else {
                    let code = errno
                    if code != ENOENT {
                        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
                        failures.append(ChatSecretRedactor.redactText(name + ": " + error.localizedDescription))
                    }
                    return nil
                }
                guard Double(info.st_mtimespec.tv_sec) + 1 >= now.addingTimeInterval(-7 * 86_400).timeIntervalSince1970 else { return nil }
                return (dir + "/" + name, info.st_mtimespec.tv_sec)
            }
            .sorted { ($0.at, $0.path) > ($1.at, $1.path) }.prefix(12)
        DoorIndex.shared.keep(only: Set(files.map(\.path)).union(helpers.map { dir + "/" + $0 }), in: dir + "/")
        var lines: [DoorLine] = []
        for file in files where Double(file.at) + 1 >= since.timeIntervalSince1970 {
            let url = URL(fileURLWithPath: file.path)
            let session = url.deletingPathExtension().lastPathComponent
            do {
                guard let kind = sessions.kind(session) else {
                    throw ToolFailureError("Conversation classification is unavailable for " + file.path, effects: .none,
                        owner: dataRoot.appendingPathComponent("chat/sessions.json").path,
                        instruction: "Reconcile this transcript with its owning session index before projecting it into other rooms.", recovery: .repair)
                }
                lines += try transcript(url, kind: kind)
            } catch {
                try Task.checkCancellation()
                failures.append(ChatSecretRedactor.redactText(session + ": " + error.localizedDescription))
            }
        }
        return (lines, failures.sorted())
    }

    private final class DoorIndex: Sendable {
        static let shared = DoorIndex()
        struct Entry {
            var inode: UInt64 = 0, offset: UInt64 = 0
            var lines: [DoorLine] = []
            var adjacentInput = false
            var personSends: Set<String> = []
        }
        let entries = Mutex<[String: Entry]>([:])
        let listings = Mutex<[String: (stamp: SnapshotTailOpLog.FileStamp, names: [String])]>([:])

        func jsonlNames(in dirURL: URL) throws -> [String] {
            let path = dirURL.standardizedFileURL.path
            let before = SnapshotTailOpLog.fileStamp(dirURL)
            if let before, case .present = before, let hit = listings.withLock({ $0[path] }), hit.stamp == before {
                return hit.names
            }
            if before == .absent {
                listings.withLock { _ = $0.removeValue(forKey: path) }
                return []
            }
            let entries: [String]
            do { entries = try FileManager.default.contentsOfDirectory(atPath: dirURL.path) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                listings.withLock { _ = $0.removeValue(forKey: path) }
                return []
            }
            let names = entries.filter { $0.hasSuffix(".jsonl") }
            if let before, case .present = before, before == SnapshotTailOpLog.fileStamp(dirURL) {
                listings.withLock { $0[path] = (before, names) }
            }
            return names
        }

        func keep(only paths: Set<String>, in dir: String) {
            entries.withLock { entries in entries = entries.filter { !$0.key.hasPrefix(dir) || paths.contains($0.key) } }
        }
    }

    private static func transcript(_ url: URL, kind: ChatThreadKind) throws -> [DoorLine] {
        try DoorIndex.shared.entries.withLock { entries in
            var info = stat()
            guard unsafe lstat(url.path, &info) == 0 else {
                entries[url.path] = nil
                if errno == ENOENT { return [] }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let size = UInt64(info.st_size), inode = UInt64(info.st_ino)
            var entry = entries[url.path] ?? .init()
            if entry.inode != inode || size < entry.offset {
                entry = .init(inode: inode)
            }
            if size > entry.offset {
                try handle.seek(toOffset: entry.offset)
                let session = url.deletingPathExtension().lastPathComponent
                let dataRoot = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                let newline = UInt8(ascii: "\n")
                var remaining = size - entry.offset
                var pending = Data()
                while remaining > 0 {
                    try Task.checkCancellation()
                    let count = Int(min(remaining, 131_072))
                    guard let chunk = try handle.read(upToCount: count), chunk.count == count else { throw CocoaError(.fileReadUnknown) }
                    remaining -= UInt64(count)
                    pending.append(chunk)
                    guard let end = pending.lastIndex(of: newline) else { continue }
                    try read(pending[..<end].split(separator: newline), session: session, kind: kind, dataRoot: dataRoot, into: &entry)
                    entry.offset += UInt64(end - pending.startIndex + 1)
                    pending.removeSubrange(pending.startIndex...end)
                    if entry.lines.count > 30 { entry.lines.removeFirst(entry.lines.count - 30) }
                }
            }
            entries[url.path] = entry
            return entry.lines
        }
    }

    private static func read(_ rows: [Data.SubSequence], session: String, kind: ChatThreadKind, dataRoot: URL, into entry: inout DoorIndex.Entry) throws {
        let own = kind.isOwnWork
        for raw in rows {
            guard case .object(let row) = try JSONValue.parse(Data(raw)) else { throw CocoaError(.fileReadCorruptFile) }
            let speech = ContactThread.Line(row)
            let metadata = speech.metadata
            guard speech.role == "user" || speech.role == "assistant" else { continue }
            if let failure = speech.provenanceFailure {
                throw ToolFailureError(failure, effects: .none,
                    owner: dataRoot.appendingPathComponent("chat/messages/\(session).jsonl").path,
                    instruction: "Repair the retained row's provenance before reading this conversation.", recovery: .repair)
            }
            guard case .string? = row["id"], case .string? = row["content"], let at = speech.date else {
                throw ToolFailureError("A complete transcript message has unreadable identity, content or time in " + session, effects: .none,
                    owner: dataRoot.appendingPathComponent("chat/messages/\(session).jsonl").path,
                    instruction: "Repair the complete message from retained transcript evidence; do not guess its timestamp or skip the corrupt row.",
                        recovery: .repair)
            }
            let content = speech.text
            switch speech.role {
            case "assistant":
                if let sent = speech.sendID {
                    if speech.byPerson { entry.personSends.insert(sent) }
                    continue
                }
                guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let index: Int?
                if let run = speech.run {
                    index = entry.lines.lastIndex { $0.run == run }
                } else if entry.adjacentInput {
                    index = entry.lines.indices.last
                } else {
                    index = nil
                }
                entry.adjacentInput = false
                guard let index else { continue }
                entry.lines[index].reply = ChatSecretRedactor.redactText(content)
                entry.lines[index].active = at
                if own { entry.lines[index].at = at }
            case "user":
                let previousCount = entry.lines.count
                defer { entry.adjacentInput = entry.lines.count > previousCount }
                guard metadata["mechanicalKind"] == nil else { continue }
                if own {
                    entry.lines.append(.init(id: speech.id, run: speech.run, session: session, at: at, door: ownDoor,
                                             text: ChatSecretRedactor.redactText(content),
                                             stamp: speech.stamp, active: at))
                    continue
                }
                guard let door = spokenDoor(speech, kind: kind) else { continue }
                var text: String
                if door == "bridge" {
                    text = ContactThread.project([speech], style: .thread).first!.text
                } else {
                    guard speech.human else { continue }
                    text = content.replacingOccurrences(of: #"^\[[^\]\n]{1,80}\]\s*(Transcript:\s*)?"#, with: "", options: .regularExpression)
                }
                text = ChatSecretRedactor.redactText(text.trimmingCharacters(in: .whitespacesAndNewlines))
                entry.lines.append(.init(id: speech.id, run: speech.run, session: session, at: at, door: door,
                                         text: text.isEmpty ? "(no text: an image or file)" : text,
                                         stamp: speech.stamp,
                                         byPerson: speech.human || speech.byPerson || speech.answers.map { entry.personSends.contains($0) } == true,
                                             active: at))
            default: continue
            }
        }
    }

    static func spokenDoor(_ speech: ContactThread.Line, kind: ChatThreadKind) -> String? {
        guard speech.role == "user", speech.metadata["mechanicalKind"] == nil else { return nil }
        if kind.isOwnWork { return ownDoor }
        if speech.contact { return "bridge" }
        guard speech.human else { return nil }
        let metadata = speech.metadata
        let surface = (metadata["origin"]?.objectValue ?? [:])["surface"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 })
            ?? (metadata["envelope"]?.objectValue ?? [:])["surface"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 })
        return surface.flatMap({ door($0) })
    }

    static func otherRoomExchanges(dataRoot: URL, identity: AgentContactIdentity, since: Date, now: Date = Date())
        throws -> (exchanges: [OtherRoomExchange], failures: [String]) {
        let (lines, failures) = try doorLines(dataRoot: dataRoot, now: now, since: since)
        let named = identity.peerNames, profile = names(dataRoot)
        let exchanges = lines.compactMap { line -> OtherRoomExchange? in
            guard line.door == "bridge", !line.byPerson, let reply = line.reply,
                  line.active > since, line.active <= now else { return nil }
            return OtherRoomExchange(id: line.session + ":" + line.id, sessionID: line.session,
                contactID: line.agent ?? "another agent", contact: clip(who(line, person: profile.person, peers: named), 80),
                agent: profile.agent, at: line.active, message: String(line.text.prefix(600)), reply: String(reply.prefix(600)))
        }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        return (exchanges, failures)
    }

    static func who(_ line: DoorLine, person: String, peers: [String: String]) -> String {
        if line.door == ownDoor { return "me" }
        return ContactThread.project([.init(text: line.text, stamp: line.stamp)], person: person, names: peers, unlistedPeer: "an agent").first!.speaker
    }
}
