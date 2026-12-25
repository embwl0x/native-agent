import NativeAgentShared
import PersistenceCore
import Foundation
import SenseCore
import Synchronization
// Blueprint: | `AgentConversationLive.swift` | What a contact is doing with a message while it is open, held in memory and shown as it moves; its first sign of life is saved on the conversation it belongs to |

public struct AgentConversationLive: Codable, Sendable, Equatable {
    public var key: String
    public var recordID: String?
    public var operationID: String?
    public var agent: String
    public var messageID: String?
    public var lane: String
    public var state: String
    public var streams: Bool
    public var startedAt: Date
    public var lastActivityAt: Date
    public var partial: String?
    public var partialChars: Int
    public var partialTruncated: Bool
    public var note: String?
    public var finishedAt: Date?
    public var firstActivityAt: Date?
}

public struct AgentConversationLiveTarget: Sendable, Hashable {
    public let dataRoot: URL
    public let recordID: String?
    public let operationID: String?
    public let agent: String

    public static func record(_ row: AgentConversationRecord, dataRoot: URL) -> Self {
        .init(dataRoot: dataRoot, recordID: row.id, operationID: row.operationID, agent: row.agent)
    }

    var key: String { recordID ?? agent }
}

public actor AgentConversationLiveHub {
    public static let shared = AgentConversationLiveHub()
    static let partialLimit = 16 * 1024

    private var entries: [AgentConversationLiveTarget: AgentConversationLive] = [:]
    private var dirty: Set<AgentConversationLiveTarget> = []
    private var pendingFlushID: UUID?
    private var publisher: (@Sendable (AgentConversationLive) -> Void)?

    public func setPublisher(_ publisher: @escaping @Sendable (AgentConversationLive) -> Void) {
        self.publisher = publisher
    }

    public func begin(_ target: AgentConversationLiveTarget, lane: String, streams: Bool = false,
                      state: String = "working", note: String? = nil) {
        entries = entries.filter { $0.key.dataRoot != target.dataRoot || $0.key.key != target.key }
        entries[target] = .started(target, lane: lane, streams: streams, state: state, note: note)
        schedule(target, now: true)
    }

    public func text(_ target: AgentConversationLiveTarget, delta: String? = nil, replace: String? = nil) {
        guard replace != nil || !(delta ?? "").isEmpty else { return }
        edit(target, activity: true) { live in
            let whole = replace ?? (live.partial ?? "") + (delta ?? "")
            live.streams = true
            live.state = "working"
            live.partialChars = replace?.count ?? live.partialChars + (delta?.count ?? 0)
            if replace != nil { live.partialTruncated = false }
            if whole.utf8.count > Self.partialLimit {
                live.partial = String(whole.suffix(Self.partialLimit / 2))
                live.partialTruncated = true
            } else { live.partial = whole }
        }
    }

    public func note(_ target: AgentConversationLiveTarget, _ text: String) {
        let clipped = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !clipped.isEmpty else { return }
        edit(target, activity: true) { $0.state = "working"; $0.note = clipped }
    }

    public func activity(_ target: AgentConversationLiveTarget) {
        edit(target, activity: true) { $0.state = "working" }
    }

    public func firstActivity(_ target: AgentConversationLiveTarget) -> Date? {
        entries[target]?.firstActivityAt
    }

    public func settle(_ target: AgentConversationLiveTarget, state: String, note: String? = nil) {
        edit(target, now: true) { live in
            live.state = state
            if let note { live.note = note }
            if ["finished", "failed"].contains(state) { live.finishedAt = Date() }
        }
    }

    private func edit(_ target: AgentConversationLiveTarget, now: Bool = false, activity: Bool = false,
                      _ change: (inout AgentConversationLive) -> Void) {
        do {
            guard var live = try entries[target] ?? AgentConversationLives(root: target.dataRoot).opened(target) else { return }
            change(&live)
            live.lastActivityAt = Date()
            let first = activity && live.firstActivityAt == nil
            if first { live.firstActivityAt = live.lastActivityAt }
            entries[target] = live
            schedule(target, now: now)
            if first, let id = target.recordID, let operation = target.operationID {
                let shown = live.redacted
                try AgentConversationStore(dataRoot: target.dataRoot).update(id: id, operationID: operation, touch: false) {
                    if ["sending", "waiting"].contains($0.phase) { $0.live = shown }
                }
            }
        } catch let error as AgentConversationStore.Failure where error.isMovedOn {
            entries[target] = nil
        } catch {
            nativeLog("AgentConversationLive: what %@ is doing could not be kept: %@", target.agent, error.localizedDescription)
        }
    }

    private func schedule(_ target: AgentConversationLiveTarget, now: Bool) {
        dirty.insert(target)
        if now { flush(); return }
        guard pendingFlushID == nil else { return }
        let id = UUID()
        pendingFlushID = id
        Task { flush(ifCurrent: id) }
    }

    private func flush(ifCurrent id: UUID) {
        guard pendingFlushID == id else { return }
        flush()
    }

    private func flush() {
        pendingFlushID = nil
        let targets = dirty
        dirty.removeAll()
        for target in targets {
            guard let live = entries[target]?.redacted else { continue }
            let shown = AgentConversationLives(root: target.dataRoot).show(live, for: target)
            if let shown { publisher?(shown) }
            if shown == nil || shown?.finishedAt != nil { entries[target] = nil }
        }
    }
}

struct AgentConversationLives: Sendable {
    struct DidChange: NotificationCenter.AsyncMessage {
        typealias Subject = NSObject
    }

    private static let shown = Mutex<[URL: [String: AgentConversationLive]]>([:])

    private let root: URL
    init(root: URL) { self.root = root.standardizedFileURL }

    func current(for row: AgentConversationRecord) -> AgentConversationLive? {
        guard ["sending", "waiting"].contains(row.phase) else { return nil }
        return [Self.shown.withLock { $0[root]?[row.id] }, row.live].compactMap(\.self).first { $0.operationID == nil || $0.operationID == row.operationID }
    }

    fileprivate func opened(_ target: AgentConversationLiveTarget) throws -> AgentConversationLive? {
        guard let id = target.recordID else { return .started(target, lane: target.agent) }
        guard let row = try AgentConversationStore(dataRoot: root).recordsUnlocked().first(where: { $0.id == id }),
              row.operationID == target.operationID, ["sending", "waiting"].contains(row.phase) else { return nil }
        return current(for: row) ?? .started(target, lane: target.agent)
    }

    fileprivate func show(_ live: AgentConversationLive, for target: AgentConversationLiveTarget) -> AgentConversationLive? {
        let row = target.recordID.flatMap { id in (try? AgentConversationStore(dataRoot: root).recordsUnlocked())?.first { $0.id == id } }
        guard target.recordID == nil || row?.operationID == target.operationID else { return nil }
        var live = live
        let working = row.map { ["sending", "waiting"].contains($0.phase) } ?? true
        if !working {
            if live.state != "failed" { live.state = "finished" }
            live.finishedAt = live.finishedAt ?? row?.updatedAt
        }
        let now = live
        Self.shown.withLock { $0[root, default: [:]][target.key] = working ? now : nil }
        NotificationCenter.default.post(DidChange())
        return live
    }

    static func settle(_ rows: [AgentConversationRecord], root: URL) {
        let ended = rows.filter { !["sending", "waiting"].contains($0.phase) }.map(\.id)
        shown.withLock { shown in for id in ended { shown[root.standardizedFileURL]?[id] = nil } }
    }
}

extension AgentConversationLive {
    static func started(_ target: AgentConversationLiveTarget, lane: String, streams: Bool = false, state: String = "working", note: String? = nil) -> Self {
        let now = Date()
        return .init(key: target.key, recordID: target.recordID, operationID: target.operationID, agent: target.agent, messageID: nil, lane: lane,
            state: state, streams: streams, startedAt: now, lastActivityAt: now, partial: nil, partialChars: 0, partialTruncated: false,
            note: note, finishedAt: nil)
    }

    var redacted: Self {
        var live = self
        live.partial = partial.map(NativeAgentSecretRedactor.redactText)
        live.note = note.map(NativeAgentSecretRedactor.redactText)
        return live
    }

    public func projection(name: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["state": .string(state), "lane": .string(lane), "streams": .bool(streams),
            "started_at": .string(NativeTimestampFormat.plainZulu(startedAt)), "last_activity_at": .string(NativeTimestampFormat.plainZulu(lastActivityAt))]
        if let partial, !partial.isEmpty {
            fields["partial_text"] = .string(partial)
            fields["partial_chars"] = .int(Int64(partialChars))
            if partialTruncated { fields["partial_truncated"] = .bool(true) }
        }
        if let note { fields["note"] = .string(note) }
        if let finishedAt { fields["finished_at"] = .string(NativeTimestampFormat.plainZulu(finishedAt)) }
        if let firstActivityAt { fields["first_activity_at"] = .string(NativeTimestampFormat.plainZulu(firstActivityAt)) }
        let who = name ?? "The agent"
        fields["detail"] = .string(state == "finished"
            ? "\(who) finished; its answer arrives through the conversation."
            : state == "failed"
            ? note ?? "\(who)'s reply failed."
            : streams
            ? "Partial text so far. The reply is not finished; the final answer replaces it."
            : state == "waiting"
            ? "Sent; \(who) has not shown activity on a live channel since. The answer arrives through the conversation."
            : "\(who) is working. This connection does not stream text; the last activity time is real.")
        return .object(fields)
    }
}
