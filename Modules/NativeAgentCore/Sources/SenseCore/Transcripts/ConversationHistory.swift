import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ConversationHistory.swift` | Exchange identity and transcript provenance; a row is unsteered only when it records no untrusted source and answers no one, the one rule for what may feed the agent's self (its history's lineage and its dreams) |

public enum ConversationHistory {
    public static func experienceIdentities(for references: [String], dataRoot: URL?) async throws -> [String: String] {
        try await ExperienceResolver(dataRoot: dataRoot).resolve(for: references, includingSourceRows: false).identities
    }

    public actor ExperienceResolver {
        private let dataRoot: URL?
        private var identities: [String: String] = [:]
        private var archived: Result<[String: [URL]], Error>?

        public init(dataRoot: URL?) { self.dataRoot = dataRoot }

        private struct Found: Sendable {
            let id: String
            let run: String?
            let original: String?
            let row: [String: JSONValue]?
        }

        @concurrent private static func rows(_ ids: Set<String>, of session: String, in file: URL, opened: Bool) async throws -> [Found] {
            func canonical(_ saved: String) -> String { UUID(uuidString: saved)?.uuidString ?? saved }
            let read = try ContactThread.savedRows(at: file) { row in
                if let room = row["sessionId"]?.stringValue, room != session { return nil }
                if opened, let id = row["id"]?.stringValue, ids.contains(canonical(id)) { return row }
                var fields = row.filter { ["id", "role", "runId"].contains($0.key) }
                let facts = row["metadata"]?.objectValue?.filter {
                    ["runId", "turnTraceId", "questionRunId", "earlierRunIds", ExchangeLineage.Receipt.key, "awaitingConsumption"].contains($0.key)
                }
                fields["metadata"] = facts.map(JSONValue.object)
                return fields
            }
            var lineage = ExchangeLineage()
            func run(_ row: [String: JSONValue]) -> String? {
                row["runId"]?.stringValue ?? row["metadata"]?.objectValue?["runId"]?.stringValue
            }
            for row in read.rows {
                guard let run = run(row), let role = row["role"]?.stringValue else { continue }
                lineage.admit(run: run, role: role, metadata: row["metadata"]?.objectValue ?? [:])
            }
            let found = read.rows.compactMap { row -> Found? in
                guard let id = row["id"]?.stringValue.map(canonical), ids.contains(id) else { return nil }
                let original = run(row)
                return Found(id: id, run: original.map { canonical(lineage.exchange($0)) },
                             original: original.map(canonical), row: opened ? row : nil)
            }
            guard read.report.isClean || ids.isSubset(of: found.map(\.id)) else {
                throw PersistenceCoreError.ioFailure("experience identity transcript is incomplete: \(session)")
            }
            return found
        }

        public func resolve(for references: [String], includingSourceRows: Bool) async throws -> (
            identities: [String: String], messages: [String: (session: String, row: [String: JSONValue])]
        ) {
            let found = try await outcomes(for: references, includingSourceRows: includingSourceRows)
            if let unread = references.lazy.compactMap({ found.unread[$0] }).first { throw unread }
            return (found.identities, found.messages)
        }

        package func outcomes(for references: [String], includingSourceRows: Bool) async throws -> (
            identities: [String: String], messages: [String: (session: String, row: [String: JSONValue])], unread: [String: any Error]
        ) {
            let known = identities
            var identities: [String: String] = [:]
            var messages: [String: (session: String?, id: String, run: String?)] = [:]
            var resolved: [String: (session: String, row: [String: JSONValue])] = [:], unread: [String: any Error] = [:]
            for reference in references {
                if !includingSourceRows, let identity = known[reference] {
                    identities[reference] = identity
                    continue
                }
                var undated = String(reference.prefix { $0 != "@" })
                for prefix in ["chat.user_turn:", "chat.assistant_turn:"] where undated.hasPrefix(prefix) {
                    let subject = undated.dropFirst(prefix.count)
                    if let separator = subject.lastIndex(of: ":") {
                        undated = "message:" + subject[..<separator] + "/" + subject[subject.index(after: separator)...]
                    }
                }
                if undated.hasPrefix("exchange:") {
                    let citation = undated.components(separatedBy: "#message:")
                    let path = citation[0].dropFirst(9).split(separator: "/", maxSplits: 1).map(String.init)
                    identities[reference] = path.count == 2
                        ? "exchange:" + path[0] + "/" + (UUID(uuidString: path[1])?.uuidString ?? path[1]) : citation[0]
                    if path.count == 2, citation.count == 2 {
                        messages[reference] = (path[0], UUID(uuidString: citation[1])?.uuidString ?? citation[1],
                                               UUID(uuidString: path[1])?.uuidString ?? path[1])
                    }
                    continue
                }
                let path = undated.dropFirst(undated.hasPrefix("message:") ? 8 : 0)
                    .split(separator: "/", maxSplits: 1).map(String.init)
                let id = path.last ?? undated
                if undated.hasPrefix("message:") || UUID(uuidString: undated) != nil {
                    let canonical = UUID(uuidString: id)?.uuidString ?? id
                    identities[reference] = "message:" + canonical
                    messages[reference] = (path.count == 2 ? path[0] : nil, canonical, nil)
                } else {
                    identities[reference] = undated
                }
            }
            guard !messages.isEmpty, let dataRoot else {
                self.identities.merge(identities) { _, new in new }
                return (identities, resolved, unread)
            }
            let sessions = Set(messages.values.compactMap(\.session))
            let unscoped = messages.values.contains { $0.session == nil }
            func files(_ archived: [String: [URL]]) throws -> [(String, URL)] {
                try unscoped ? ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: archived)
                    : sessions.sorted().flatMap {
                        try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: $0, archived: archived)
                    }
            }
            let byID = Dictionary(grouping: messages, by: { $0.value.id })
            var readFiles: Set<URL> = []
            func read(_ files: [(String, URL)], isolation: isolated ExperienceResolver) async throws {
                for (session, file) in files {
                    guard messages.values.contains(where: { $0.session == nil || $0.session == session }),
                          readFiles.insert(file.standardizedFileURL).inserted else { continue }
                    let wanted = Set(messages.values.filter { $0.session == nil || $0.session == session }.map(\.id))
                    let rows: [Found]
                    do { rows = try await Self.rows(wanted, of: session, in: file, opened: includingSourceRows) }
                    catch let stopped as CancellationError { throw stopped }
                    catch {
                        for (reference, message) in messages where message.session == nil || message.session == session {
                            unread[reference] = unread[reference] ?? error
                        }
                        continue
                    }
                    for found in rows {
                        for (reference, message) in byID[found.id] ?? [] where messages[reference] != nil
                            && (message.session == nil || message.session == session)
                            && (message.run == nil || message.run == found.run || message.run == found.original) {
                            if let row = found.row { resolved[reference] = (session, row) }
                            if let run = found.run, !run.isEmpty {
                                identities[reference] = "exchange:\(session)/\(run)"
                            }
                            messages[reference] = nil
                            unread[reference] = nil
                        }
                    }
                    if messages.isEmpty { break }
                }
            }
            try await read(files([:]), isolation: self)
            if !messages.isEmpty {
                let archive: Result<[String: [URL]], Error>
                if let cached = archived {
                    archive = cached
                } else {
                    archive = Result { try ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot) }
                    archived = archive
                }
                switch archive {
                case .success(let archived): try await read(files(archived), isolation: self)
                case .failure(let error): for reference in messages.keys { unread[reference] = unread[reference] ?? error }
                }
            }
            for reference in unread.keys { identities[reference] = nil }
            self.identities.merge(identities) { _, new in new }
            return (identities, resolved, unread)
        }
    }

    package static func admitsContinuity(
        role: String,
        metadata: [String: JSONValue]?,
        participant: String,
        source: String?,
        scope: String?
    ) -> Bool {
        guard ["user", "assistant"].contains(role) else { return true }
        guard let actual = continuityBinding(role: role, metadata: metadata),
              let expected = continuityBinding(participant: participant, source: source, scope: scope) else { return false }
        return actual == expected
    }

    package static func unsteered(_ metadata: [String: JSONValue]?) -> Bool {
        metadata?["untrusted_sources"] == .array([]) && metadata?["answerFor"] == nil
    }

    package static func continuityBinding(role: String, metadata: [String: JSONValue]?) -> JSONValue? {
        guard let metadata else { return nil }
        guard role != "user" || metadata["mechanicalKind"] == nil,
              case .object(let envelope)? = metadata["envelope"],
              let surface = continuityString(envelope["surface"]) else { return nil }
        if let agent = continuityString(envelope["agent"]) {
            guard agent != "self", !agent.hasPrefix("bot:") else { return nil }
            let participant: String
            if let user = continuityString(envelope["userId"]), !user.isEmpty { participant = "peer:" + user }
            else {
                guard !["agent", "peer", ""].contains(agent) else { return nil }
                participant = "peer:" + agent
            }
            return continuityBinding(participant: participant, source: nil, scope: nil)
        }
        guard metadata["origin"] == nil else { return nil }
        if ["chat", "ios"].contains(surface) {
            return continuityBinding(participant: "local_operator", source: nil, scope: nil)
        }
        guard let user = continuityString(envelope["userId"]), !user.isEmpty,
              let chat = continuityString(envelope["chatId"]) else { return nil }
        return continuityBinding(
            participant: surface + ":" + user,
            source: surface,
            scope: chat + "\u{1F}" + (continuityString(envelope["threadId"]) ?? ""))
    }

    private static func continuityBinding(participant: String, source: String?, scope: String?) -> JSONValue? {
        if participant == "local_operator" || (participant.hasPrefix("peer:") && participant.count > 5) {
            return .object(["participant": .string(participant)])
        }
        guard !participant.isEmpty, let source, !source.isEmpty, let scope, !scope.isEmpty else { return nil }
        return .object(["participant": .string(participant), "source": .string(source), "scope": .string(scope)])
    }

    private static func continuityString(_ value: JSONValue?) -> String? {
        guard case .string(let text)? = value else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
