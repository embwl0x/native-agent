import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+MemoryReading.swift` | One memory opened in place on the Mac (`memories.reading`, items `memory:`, `rejected:` and `proposal:`): where it stands, its words beside the form that corrects them, when it was kept, every source it rests on (how it came to be known, and each conversation it came up in leading to its own message; a dream; the memory it replaced) and what it touches in the graph; a memory that was replaced opens as past, its words only, and one the agent never went by does not open; never served to the phone |

extension NativeAgentEngine {
    func registerMemoryReading() async {
        await pages.register(page: Self.memoryReadingPage, contains: { item in
            Self.searchesMemories(item) || MemoriesFaceTarget(row: item)?.reads == true
        }, item: { [self] item, request in
            if Self.searchesMemories(item) { return try await memoryFindings(item, request: request) }
            return try await memoryReading(item)
        })
        await pages.register(page: Self.memoryReadingPage, contains: { $0.hasPrefix(Self.memoryWordsKey) }, body: { [self] key in
            let text = try await memoryWords(of: String(key.dropFirst(Self.memoryWordsKey.count)))
            return (text, try StableHash.sortedJSONSHA256(text))
        })
    }

    nonisolated func pageOwner(_ page: String, surface: String?) throws -> PartFaces {
        guard surface == "ios" else { return pages }
        guard page.split(separator: "/").first.map(String.init) != Self.memoryReadingPage else {
            throw PartCallError(code: "other_door", message: "This reading of my memories opens on the Mac.")
        }
        return page.split(separator: "/").first == "memories" ? phoneMemoryPages : pages
    }

    private static let memoryWordsKey = "words:"

    @concurrent private func memoryWords(of item: String) async throws -> String {
        let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
        guard case .memory(let id)? = MemoriesFaceTarget(row: item) else {
            return ContextSecretContentPolicy.redactedFragment(try await proposal(of: item, storage: storage).wording)
        }
        return ContextSecretContentPolicy.redactedFragment(try await openable(id, storage: storage).wording)
    }

    nonisolated static var memoryGone: PartCallError { .init(code: "memory_gone", message: "I don't have this one any more.") }
    nonisolated static var memoryPast: PartCallError { .init(code: "memory_past", message: "This isn't something I go by now; nothing was sent.") }

    @concurrent public func checkMemoryOpens(_ id: String) async throws { _ = try await memoryReading(MemoriesFaceTarget.memory(id).row) }

    private func openable(_ id: String, storage: MemoryStorage) async throws -> StoredMemory {
        guard let stored = try await storage.memory(id: id) else { throw Self.memoryGone }
        guard stored.isHeld() || stored.isReplaced else {
            throw PartCallError(code: "memory_not_held", message: "This isn't something I go by now, so it doesn't open.")
        }
        return stored
    }

    @concurrent private func memoryReading(_ item: String) async throws -> PartFace {
        let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
        guard let target = MemoriesFaceTarget(row: item) else { throw Self.memoryGone }
        var face: PartFace
        let words: String
        switch target {
        case .memory(let id) where PresentationChoice.isMemory(id):
            guard let choice = try await storage.presentationMemories().first(where: { $0.id == id }) else { throw Self.memoryGone }
            words = choice.document
            face = PartFace(sections: [try wordsSection(words, item: item)])
        case .memory(let id):
            let stored = try await openable(id, storage: storage)
            words = stored.wording
            face = try await keptReading(stored, item: item, storage: storage)
        case .proposal, .rejected:
            let stored = try await proposal(of: item, storage: storage)
            words = stored.wording
            face = try await proposalReading(stored, item: item, storage: storage)
        case .graph, .upkeep: throw Self.memoryGone
        }
        let title = PartFace.oneLine(ContextSecretContentPolicy.redactedFragment(words), limit: 80)
        face.opened = .init(link: target.link, title: title.isEmpty ? "An empty note" : title)
        return face
    }

    private func proposal(of item: String, storage: MemoryStorage) async throws -> StoredProposal {
        switch MemoriesFaceTarget(row: item) {
        case .proposal(let id)?, .rejected(let id)?:
            guard let proposal = try await storage.visibleProposal(id: id) else { throw Self.memoryGone }
            return proposal
        default: throw Self.memoryGone
        }
    }

    private func wordsSection(_ content: String, item: String) throws -> PartFace.Section {
        let text = ContextSecretContentPolicy.redactedFragment(content)
        return .init(id: "words", rows: [], block: .init(key: Self.memoryWordsKey + item,
            text: text.utf8.count <= PartFace.Block.inlineByteLimit ? text : nil, copy: true,
            read: .init("memory.words", ["item": .string(item)]), revision: try StableHash.sortedJSONSHA256(text)), beside: "words")
    }

    private func keptReading(_ stored: StoredMemory, item: String, storage: MemoryStorage) async throws -> PartFace {
        let text = ContextSecretContentPolicy.redactedFragment(stored.content)
        let standing = try await memoryStanding(stored, storage: storage)
        var sections: [PartFace.Section] = standing.isEmpty ? [] : [.init(id: "standing", style: .list, rows: standing)]
        sections.append(try wordsSection(stored.wording, item: item))
        guard stored.isHeld() else { return PartFace(sections: sections) }
        sections.append(.init(id: "correct", title: "Correct this", rows: [], folded: true, block: .init(kind: "form", key: "correct",
            revision: try StableHash.sortedJSONSHA256(ContextSecretContentPolicy.redactedFragment(stored.wording)), fields: [
                .init(id: "wrong", label: "What's wrong", kind: "line", value: .string(""), placeholder: "Say it in a sentence, or change the words below"),
                .init(id: "words", label: "What it should say", kind: "lines", value: .string(text)),
            ], submit: [.init(id: "send", label: "Send", role: .primary, call: .init(Self.correctAction, ["id": .string(stored.id)]))],
            doors: ["mac"]), beside: "words"))
        let record = MindCore.MemoryRecord(stored: stored)
        var facts = [PartFace.Row(id: "kept", title: "Kept", value: Self.memoryDate(stored.createdAt))]
        if stored.updatedAt != stored.createdAt { facts.append(.init(id: "changed", title: "Last changed", value: Self.memoryDate(stored.updatedAt))) }
        if let warning = MemorySenseProvenance.warning(in: stored.metadata) { facts.append(.init(id: "warning", title: warning, tone: .failed)) }
        let id = PartFace.Value.string(stored.id)
        facts.append(.init(id: "pin", title: record.pinned == true ? "Pinned to the top" : "Not pinned", actions: [record.pinned == true
            ? .init(id: "unpin", label: "Unpin", call: .init("memory.rewrite", ["id": id, "pinned": .bool(false)]))
            : .init(id: "pin", label: "Pin to the top", call: .init("memory.pin", ["id": id]))]))
        sections.append(.init(id: "facts", style: .list, rows: facts))
        sections += try await restsOn(metadata: stored.metadata, source: stored.source, observed: stored.observedAt, memory: stored.id, storage: storage)
        let ties = try await storage.ties(of: stored.id)
        if !ties.isEmpty {
            sections.append(.init(id: "touches", title: "What it touches", style: .list, rows: ties.enumerated().map { index, tie in
                .init(id: "tie:\(index):" + tie.entity, title: ContextSecretContentPolicy.redactedFragment(tie.name.isEmpty ? tie.kind : tie.name),
                      detail: tie.relation.replacing("_", with: " "), value: tie.kind.replacing("_", with: " "),
                      open: "page:knowledge/entity:" + tie.entity)
            }))
        }
        return PartFace(sections: sections)
    }

    private func proposalReading(_ proposal: StoredProposal, item: String, storage: MemoryStorage) async throws -> PartFace {
        let decided = proposal.resolvedAt.flatMap(Self.memoryDate)
        var standing: PartFace.Row
        switch proposal.status {
        case "pending" where MemoryStore.awaitsReview(content: proposal.content, metadata: proposal.metadata):
            standing = .init(id: "decide", title: "Waiting for you", detail: "I haven't kept this yet.", tone: .attention, actions: Self.reviewLevers(proposal.id))
            if let before = proposal.metadata?.objectValue?[MemoryManagerLane.supersedesKey]?.stringValue, try await storage.memory(id: before)?.isHeld() == true {
                standing.open = MemoriesFaceTarget.memory(before).link
                standing.detail = "It would replace something I keep now. Open this to see it."
            }
        case "pending": standing = .init(id: "decided", title: "This isn't waiting for you", tone: .quiet)
        case "accepted": standing = .init(id: "decided", title: "I kept this", value: decided, tone: .done)
        case "rejected":
            standing = .init(id: "decided", title: "I didn't keep this", detail: proposal.rejectionReason.map(ContextSecretContentPolicy.redactedFragment),
                             value: decided, tone: .quiet)
        case "superseded": standing = .init(id: "decided", title: "Something newer took its place", value: decided, tone: .quiet)
        default: standing = .init(id: "decided", title: "I can't tell what became of this", detail: "It's marked \u{201C}\(proposal.status)\u{201D}.", tone: .quiet)
        }
        let sections = [PartFace.Section(id: "standing", style: .list, rows: [standing]), try wordsSection(proposal.wording, item: item),
                        .init(id: "facts", style: .list, rows: [.init(id: "staged", title: "Came up", value: Self.memoryDate(proposal.stagedAt))])]
        return PartFace(sections: sections + (try await restsOn(metadata: proposal.metadata, source: proposal.source, observed: nil, memory: nil, storage: storage)))
    }

    nonisolated static func memoryDate(_ stamp: String) -> String? {
        UserDisplayFormatters.parseISOTimestamp(stamp)?.formatted(date: .long, time: .shortened)
    }

    private struct SourcePlace {
        let session: String
        let message: String?
        let at: String?
        var said: String?
        var date: Date? { at.flatMap(UserDisplayFormatters.parseISOTimestamp) }

        init?(_ fields: [String: JSONValue], at: String?) {
            guard let session = fields["session_id"]?.stringValue else { return nil }
            self.session = session
            message = fields["message_id"]?.stringValue ?? fields["history"]?.stringValue.map(Self.message)
            self.at = at
            if let words = fields["words"]?.stringValue {
                let who = fields["speaker"]?.stringValue == "user" ? "You: " : ""
                said = who + "\u{201C}" + ContextSecretContentPolicy.redactedFragment(words) + "\u{201D}"
            }
        }

        static func message(_ history: String) -> String { history.hasPrefix("history:") ? String(history.dropFirst("history:".count)) : history }

        func isSame(as other: Self) -> Bool { session == other.session && (message == other.message || message == nil) }
    }

    private func restsOn(metadata: JSONValue?, source: String?, observed: String?, memory id: String?, storage: MemoryStorage) async throws -> [PartFace.Section] {
        let fields = metadata?.objectValue ?? [:]
        var places: [SourcePlace] = []
        func add(_ fields: [String: JSONValue]?, at: String?) {
            guard let fields, let place = SourcePlace(fields, at: at), !places.contains(where: place.isSame(as:)) else { return }
            places.append(place)
        }
        add(fields["evidence"]?.objectValue, at: observed ?? fields["observed_at"]?.stringValue)
        add(fields, at: fields["turn_at"]?.stringValue ?? observed)
        for occurrence in fields["duplicate_occurrences"]?.arrayValue ?? [] {
            add(occurrence.objectValue, at: occurrence.objectValue?["turn_at"]?.stringValue)
        }
        if let id {
            for moment in try await storage.corrections(of: id) {
                var occurrence: [String: JSONValue] = [:]
                occurrence["session_id"] = moment.session.map(JSONValue.string)
                occurrence["history"] = moment.history.map(JSONValue.string)
                add(occurrence, at: moment.at)
            }
        }
        for session in fields["supporting_session_ids"]?.arrayValue ?? [] where !places.contains(where: { $0.session == session.stringValue }) {
            add(["session_id": session], at: nil)
        }
        let known = places.isEmpty ? [:] : Dictionary(try await transcripts.list().map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { first, _ in first })
        var dated: [(at: Date?, row: PartFace.Row)] = []
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, [metadata])
        for (index, root) in (MemoryDataProvenance.rootsJSON(metadata, trust: trust).arrayValue ?? []).enumerated() {
            guard let line = root.objectValue?["line"]?.stringValue else { continue }
            let at = root.objectValue?["at"]?.stringValue
            dated.append((at.flatMap(UserDisplayFormatters.parseISOTimestamp), .init(id: "root:\(index)", title: line, at: at)))
        }
        for (index, place) in places.enumerated() {
            let title = known[place.session]
            dated.append((place.date, .init(id: "place:\(index)", title: title ?? "A conversation that isn't here any more", detail: place.said, at: place.at,
                open: title == nil ? nil : place.message.map { "message:" + place.session + "/" + $0 } ?? "chat:" + place.session)))
        }
        for name in Set([source].compactMap { $0 } + (fields["source_history"]?.arrayValue ?? []).compactMap(\.stringValue)).sorted() where name.hasPrefix("dream:") {
            let day = String(name.dropFirst("dream:".count))
            dated.append((UserDisplayFormatters.parseISOTimestamp(day + "T00:00:00Z"), .init(id: name, title: "A dream of mine, \(day)", open: name)))
        }
        if fields[MemoryBringBack.originKey]?.stringValue != nil {
            dated.append((nil, .init(id: "brought-back", title: "Brought back from an older copy of my memory")))
        }
        if let id {
            for before in try await storage.replaced(by: id) where before.id != id {
                let at = before.metadata?.objectValue?["corrected_at"]?.stringValue
                dated.append((at.flatMap(UserDisplayFormatters.parseISOTimestamp), .init(id: "before:" + before.id, title: "It replaced what I kept before",
                    detail: TodayWords.line(ContextSecretContentPolicy.redactedFragment(before.wording), limit: 160), at: at,
                    open: MemoriesFaceTarget.memory(before.id).link)))
            }
        }
        guard !dated.isEmpty else { return [] }
        let rows = dated.enumerated().sorted { lhs, rhs in
            let left = lhs.element.at ?? .distantFuture, right = rhs.element.at ?? .distantFuture
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element.row)
        return stride(from: 0, to: rows.count, by: 256).map { at in
            .init(id: at == 0 ? "rests" : "rests:\(at)", title: at == 0 ? "What it rests on" : nil, style: .list, rows: Array(rows[at..<min(at + 256, rows.count)]))
        }
    }
}
