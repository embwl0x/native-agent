import Foundation
import NativeAgentShared
import AppIntents
import SwiftUI
import Observation
// Blueprint: | `iCloudSyncEngine+Transcripts.swift` | Versioned transcripts, history and paired Other Rooms eligibility across session and chat publications |

extension iCloudSyncEngine {
    struct RoomWindow {
        let generation: Int
        let start: Date
        let hasOlder: Bool
        let publishedIDs: Set<String>
    }

    struct PublishedTranscript: Equatable, Sendable {
        var records: [ChatMessageRecord] { didSet { indexRecords() } }
        private(set) var publishedIDs: Set<UUID> = []
        private(set) var recordMessageIDs: Set<UUID> = []
        var messages: [ChatMessage]
        var otherRooms: [OtherRoomExchange]?
        var generation: Int?
        var hasOlder: Bool
        var historyRecordIDs: Set<String>
        var readError: String?

        init(records: [ChatMessageRecord], messages: [ChatMessage], otherRooms: [OtherRoomExchange]? = nil, generation: Int?,
             hasOlder: Bool = false, historyRecordIDs: Set<String> = [], readError: String? = nil) {
            self.records = records
            self.messages = messages
            self.otherRooms = otherRooms
            self.generation = generation
            self.hasOlder = hasOlder
            self.historyRecordIDs = historyRecordIDs
            self.readError = readError
            indexRecords()
        }

        private mutating func indexRecords() {
            var published = Set<UUID>(), all = Set<UUID>()
            for record in records {
                if let id = UUID(uuidString: record.id) {
                    published.insert(id)
                    all.insert(id)
                } else {
                    all.insert(record.mobileMessageID)
                }
            }
            publishedIDs = published
            recordMessageIDs = all
        }
    }

    func adoptChatTranscripts(_ incoming: [String: PublishedTranscript], completeSnapshot: Bool = true) {
        var next = chatTranscripts
        var events: [String: OtherRoomExchange] = [:]
        var conflicts = Set<String>()
        if completeSnapshot { roomWindows.removeAll(keepingCapacity: true) }
        for (session, var published) in incoming {
            if let failure = published.readError {
                published.otherRooms = nil
                if var current = next[session] {
                    current.readError = failure
                    next[session] = current
                } else { next[session] = published }
                continue
            }
            let isEmpty = published.records.isEmpty && published.messages.isEmpty
            guard !isEmpty || published.generation != nil else { continue }
            if let current = next[session] {
                let unversionedToolOnly = published.generation == nil && published.messages.isEmpty
                if let applied = current.generation {
                    guard let generation = published.generation, generation >= applied else { continue }
                    if isEmpty && generation == applied { continue }
                } else if unversionedToolOnly, !current.messages.isEmpty, !current.records.isEmpty {
                    continue
                }
                let canonicalIDs = Set(published.messages.map(\.id))
                let canonicalUsers = Set(published.messages.filter { $0.role == .user }.compactMap(\.runId))
                let terminalRuns = Set(published.messages.filter {
                    $0.isTerminalReply
                }.compactMap(\.runId))
                let unfinished = ChatStore.shared.pendingExchanges.values.filter { $0.sessionID == session }
                let unfinishedIDs = Set(unfinished.flatMap {
                    [$0.placeholderID, $0.request.appendedUserId].compactMap { $0 }
                }).union(ChatStore.shared.queuedSends.filter { $0.sessionID == session }.flatMap {
                    [$0.id, $0.placeholderID, $0.userMessageID].compactMap { $0 }
                })
                let kept = current.messages.filter { row in
                    guard !canonicalIDs.contains(row.id) else { return false }
                    if unversionedToolOnly { return true }
                    if isEmpty {
                        return unfinishedIDs.contains(row.id) || row.isStreaming || row.awaitingMacTranscript
                    }
                    if let run = row.runId {
                        if row.role == .user, canonicalUsers.contains(run) { return false }
                        if terminalRuns.contains(run) { return false }
                    }
                    return unfinishedIDs.contains(row.id) || row.isStreaming || row.awaitingMacTranscript
                }
                let canonicalRecordIDs = Set(published.records.map { $0.id.lowercased() })
                var historyRecords: [ChatMessageRecord] = []
                if published.hasOlder, !current.historyRecordIDs.isEmpty, let first = published.records.first,
                   let boundary = current.records.firstIndex(where: { $0.id.lowercased() == first.id.lowercased() }) {
                    historyRecords = current.records[..<boundary].filter { !canonicalRecordIDs.contains($0.id.lowercased()) }
                    published.hasOlder = current.hasOlder
                }
                let historyMessageIDs = Set(historyRecords.map(\.mobileMessageID))
                let history = current.messages.filter {
                    historyMessageIDs.contains($0.id) && !canonicalIDs.contains($0.id)
                }
                var firstByID: [UUID: Int] = [:]
                var firstByRun: [ChatMessage.Role: [String: Int]] = [:]
                for (index, row) in current.messages.enumerated().reversed() {
                    firstByID[row.id] = index
                    if let run = row.runId { firstByRun[row.role, default: [:]][run] = index }
                }
                for index in published.messages.indices {
                    let row = published.messages[index]
                    let match = [firstByID[row.id], row.runId.flatMap { firstByRun[row.role]?[$0] }].compactMap { $0 }.min()
                    let local = match.map { current.messages[$0] }
                    let attachments = Dictionary((local?.attachments ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    if let local, row.textExtent.isExcerpt {
                        let prefix = row.textExtent.excerptText(row.text)
                        let localText = local.textExtent.excerptText(local.text)
                        if localText.count > prefix.count, localText.hasPrefix(prefix) {
                            published.messages[index].text = local.text
                            published.messages[index].textExtent = local.textExtent
                        }
                    }
                    for attachment in published.messages[index].attachments.indices
                    where published.messages[index].attachments[attachment].type != "image"
                        && published.messages[index].attachments[attachment].base64 == nil {
                        let id = published.messages[index].attachments[attachment].id
                        published.messages[index].attachments[attachment].base64 =
                            attachments[id]?.base64
                    }
                }
                if !historyRecords.isEmpty { published.records = historyRecords + published.records }
                published.historyRecordIDs = current.historyRecordIDs.intersection(published.records.map { $0.id.lowercased() })
                published.messages = history + published.messages + kept.filter { !historyMessageIDs.contains($0.id) }
            }
            if completeSnapshot, let rooms = published.otherRooms, let generation = published.generation,
               let latest = incoming[session],
               let start = latest.records.first.flatMap({ UserDisplayFormatters.parseISOTimestamp($0.createdAt) }) {
                let visible = rooms.filter { $0.sessionID != session }
                roomWindows[session] = RoomWindow(generation: generation, start: start, hasOlder: latest.hasOlder,
                    publishedIDs: Set(visible.map(\.id)))
                for event in visible {
                    if let prior = events[event.id], prior != event { conflicts.insert(event.id) }
                    events[event.id] = event
                }
            } else {
                roomWindows[session] = nil
            }
            published.otherRooms = nil
            next[session] = published
        }
        if completeSnapshot {
            let active = Set([ChatStore.shared.transcriptSessionKey]
                + ChatStore.shared.pendingExchanges.values.map { $0.sessionID ?? ChatStore.nilQueueSessionKey }
                + ChatStore.shared.queuedSends.map { $0.sessionID ?? ChatStore.nilQueueSessionKey })
            next = next.filter { incoming[$0.key] != nil || active.contains($0.key) }
            acceptedOtherRooms = events.values.filter { !conflicts.contains($0.id) }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        }
        projectRooms(into: &next, full: completeSnapshot)
        if next != chatTranscripts { chatTranscripts = next }
    }

    func refreshRoomEligibility() {
        guard !roomWindows.isEmpty else { return }
        var next = chatTranscripts
        projectRooms(into: &next)
        if next != chatTranscripts { chatTranscripts = next }
    }

    private func projectRooms(into next: inout [String: PublishedTranscript], full: Bool = false, paged: String? = nil) {
        let previous = Set(chatTranscripts.compactMap { $0.value.otherRooms == nil ? nil : $0.key })
        guard !roomWindows.isEmpty || !previous.isEmpty else { return }
        var eligible = Set<String>()
        if !roomWindows.isEmpty, snapshotPairingIsCurrent {
            for session in sessions where session.archived != true {
                guard let window = roomWindows[session.id], let chat = next[session.id],
                      chat.generation == window.generation, chat.readError == nil,
                      (session.transcriptGeneration ?? window.generation) <= window.generation else { continue }
                eligible.insert(session.id)
            }
        }
        let changed = eligible != previous
        guard full || changed || paged != nil else { return }
        for session in previous.subtracting(eligible) { next[session]?.otherRooms = nil }
        var shared = Set<String>()
        for session in eligible {
            if let window = roomWindows[session] { shared.formUnion(window.publishedIDs) }
        }
        for session in eligible {
            guard let window = roomWindows[session], let row = next[session],
                  full || !previous.contains(session) || session == paged || (changed && !row.historyRecordIDs.isEmpty) else { continue }
            guard let first = row.records.first.flatMap({ UserDisplayFormatters.parseISOTimestamp($0.createdAt) }) else {
                next[session]?.otherRooms = nil
                continue
            }
            next[session]?.otherRooms = acceptedOtherRooms.filter { event in
                event.sessionID != session && (window.publishedIDs.contains(event.id)
                    || (window.hasOlder && event.at >= first && event.at < window.start && shared.contains(event.id)))
            }
        }
    }

    func otherRooms(for session: String) -> [OtherRoomExchange] {
        chatTranscripts[session]?.otherRooms ?? []
    }

    func transcriptRead(for sessionID: String?) -> MacTranscriptRead {
        guard let sessionID, let published = chatTranscripts[sessionID] else { return .unavailable }
        if published.readError != nil { return .unavailable }
        return .published(
            published.messages,
            generation: published.generation
        )
    }

    nonisolated static func transcriptMap(
        _ rows: [ChatTranscriptSnapshot]
    ) async -> [String: PublishedTranscript] {
        await Task.detached(priority: .userInitiated) {
            var out: [String: PublishedTranscript] = [:]
            for row in rows {
                let clean = row.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { continue }
                do {
                    let records = try row.messages.map(ChatMessageRecord.canonical)
                    out[clean] = PublishedTranscript(
                        records: records,
                        messages: try ChatMessage.projectChatRecords(records, legacyExcerpt: .snapshotExcerpt),
                        otherRooms: row.otherRooms,
                        generation: row.transcriptGeneration,
                        hasOlder: row.hasOlder ?? false,
                        readError: row.readError)
                } catch {
                    out[clean] = PublishedTranscript(records: [], messages: [],
                        generation: row.transcriptGeneration,
                        readError: "The Mac transcript projection could not be read: \(error.localizedDescription)")
                }
            }
            return out
        }.value
    }

    func chatHistoryPage(sessionID: String, beforeID: String? = nil, throughID: String? = nil,
                         limit: Int = 80) async throws -> [ChatMessage] {
        let lifecycle = lifecycleGeneration
        var payload = ["sessionId": sessionID, "limit": String(limit)]
        payload["beforeId"] = beforeID
        payload["throughId"] = throughID
        let result = try requireSuccessfulActionResponse(await sendActionAndWait(
            .make(action: "chat_history_page", payload: payload)))
        guard let raw = result["messages"] else { throw SyncError.persistence("The Mac did not return the messages.") }
        let (records, messages) = try await Task.detached(priority: .userInitiated) {
            let records = try JSONDecoder().decode([ChatMessageRecord].self, from: Data(raw.utf8)).map(ChatMessageRecord.canonical)
            return (records, try ChatMessage.projectChatRecords(records, legacyExcerpt: .historyExcerpt))
        }.value
        guard lifecycle == lifecycleGeneration else { throw CancellationError() }
        let generation = result["transcriptGeneration"].flatMap(Int.init)
        let hasOlder = result["hasOlder"] == "true"
        if let current = chatTranscripts[sessionID]?.generation, let generation, generation < current {
            throw CancellationError()
        }
        if beforeID != nil || throughID != nil {
            guard var current = chatTranscripts[sessionID] else { throw CancellationError() }
            let incomingRecordIDs = Set(records.map { $0.id.lowercased() })
            let recordInsertion: Int
            if let beforeID {
                guard let anchor = current.records.firstIndex(where: { $0.id.lowercased() == beforeID.lowercased() }) else {
                    throw CancellationError()
                }
                recordInsertion = anchor
            } else {
                recordInsertion = current.records.firstIndex { incomingRecordIDs.contains($0.id.lowercased()) } ?? current.records.endIndex
            }
            let preceding = current.records[..<recordInsertion].filter { !incomingRecordIDs.contains($0.id.lowercased()) }
            let following = current.records[recordInsertion...].filter { !incomingRecordIDs.contains($0.id.lowercased()) }
            current.records = preceding + records + following
            let firstIndex = Dictionary(current.messages.enumerated().map { ($0.element.id, $0.offset) },
                                        uniquingKeysWith: { first, _ in first })
            if beforeID != nil {
                if preceding.isEmpty { current.hasOlder = hasOlder }
                let insertion = preceding.reversed().lazy.compactMap { firstIndex[$0.mobileMessageID] }.first.map { $0 + 1 }
                    ?? current.messages.startIndex
                current.messages.insert(contentsOf: messages.filter { firstIndex[$0.id] == nil }, at: insertion)
            } else {
                for row in messages {
                    guard let index = firstIndex[row.id] else { continue }
                    current.messages[index] = row
                }
            }
            current.historyRecordIDs.formUnion(incomingRecordIDs)
            if current.generation != generation { roomWindows[sessionID] = nil }
            if let generation { current.generation = generation }
            var next = chatTranscripts
            next[sessionID] = current
            projectRooms(into: &next, paged: sessionID)
            chatTranscripts = next
        } else {
            adoptChatTranscripts([sessionID: .init(records: records, messages: messages,
                generation: generation, hasOlder: hasOlder)], completeSnapshot: false)
        }
        return messages
    }

}

extension ChatMessageRecord {
    nonisolated static func canonical(_ record: ChatMessageRecord) throws -> ChatMessageRecord {
        var record = record
        record.interactionJSON = try canonicalJSON(record.interactionJSON)
        record.interactionDescriptorJSON = try canonicalJSON(record.interactionDescriptorJSON)
        record.cardFaceJSON = try canonicalJSON(record.cardFaceJSON)
        if var metadata = record.metadata {
            metadata.inputJSON = try canonicalJSON(metadata.inputJSON)
            record.metadata = metadata
        }
        return record
    }

    private nonisolated static func canonicalJSON(_ text: String?) throws -> String? {
        guard let text else { return nil }
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
