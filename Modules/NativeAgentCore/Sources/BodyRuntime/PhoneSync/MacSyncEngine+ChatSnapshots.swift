import Foundation
import PersistenceCore
import NativeAgentShared
import NativeAgentCore
import MindCore
import SenseCore
// Blueprint: | `MacSyncEngine+ChatSnapshots.swift` | Bounded phone session index, pins and transcript reads at the pass revision. |

extension MacSyncEngine {
    func writeChatSessionSnapshots(
        includeTranscripts: Bool,
        snapshotDir: URL,
        lifecycleGeneration: UInt64
    ) async {
        let readRevision = Date().timeIntervalSince1970
        var changed: [String: SnapshotCommit] = [:]
        var skipped: [String: String] = [:]
        var attempted = Set<String>()
        func write<T: Encodable & Sendable>(_ value: T, filename: String) async {
            await writeSnapshot(value, to: filename, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                changed: &changed, skipped: &skipped, attempted: &attempted)
        }
        do {
            let api = try sync.owner
            let sessions = try await api.transcripts.list()
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
            let navigation = api.transcripts.navigation(for: sessions)
            await write(sessions, filename: "sessions.json")
            await write(navigation, filename: "pinned_chat_sessions.json")
            if includeTranscripts {
                do {
                    let selected = try transcriptSnapshotSessions(from: sessions, navigation: navigation)
                    let transcripts = try await chatTranscriptSnapshots(for: selected, api: api)
                    await writeSnapshot(.built(transcripts), to: "chat_transcripts.json", in: snapshotDir,
                        lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                        changed: &changed, skipped: &skipped, attempted: &attempted, alreadyWireBytes: true)
                } catch {
                    attempted.insert("chat_transcripts")
                    skipped["chat_transcripts"] = "transcripts unavailable: \(error.localizedDescription)"
                }
            }
        } catch {
            attempted = ["sessions", "pinned_chat_sessions"]
            if includeTranscripts { attempted.insert("chat_transcripts") }
            for group in attempted { skipped[group] = "sessions unavailable: \(error.localizedDescription)" }
        }
        await commitSnapshots(changed, skipped: skipped, attempted: attempted, in: snapshotDir,
            lifecycleGeneration: lifecycleGeneration, readRevision: readRevision)
        await sync.retryRequestedResults()
    }

    func transcriptSnapshotSessions(from sessions: [ChatSession], navigation: ChatSessionNavigation) throws -> [ChatSession] {
        let mobileSourceKey = try NativeAgentICloudBridgeConstants.mobileSourceKey
        var seen = Set<String>()
        var out: [ChatSession] = []
        func append(_ session: ChatSession?) {
            guard let session,
                  session.archived != true,
                  seen.insert(session.id).inserted else { return }
            out.append(session)
        }
        let currentID = navigation.anchor?.sessionId
        append(sessions.first { $0.id == currentID })
        append(sessions.first(where: {
            $0.sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines) == "app"
                && $0.archived != true
        }))
        append(sessions.first(where: {
            ($0.sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines) == mobileSourceKey
                || (($0.source ?? "").lowercased() == "ios" && ($0.sourceKey ?? "").isEmpty))
                && $0.archived != true
        }))
        let remainingPins = navigation.rows.filter(\.isPinned).map(\.session).filter { !seen.contains($0.id) && $0.archived != true }
        let room = max(0, Self.transcriptSnapshotSessionCeiling - out.count)
        let selectedPins = Array(
            remainingPins
                .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
                .prefix(room)
        )
        for session in selectedPins {
            append(session)
        }
        for session in sessions.sorted(by: { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }) {
            guard out.count < Self.transcriptSnapshotSessionCeiling else { break }
            guard !["agent-bridge", "bot"].contains((session.source ?? "").lowercased()) else { continue }
            append(session)
        }
        return out
    }

    static let transcriptSnapshotSessionCeiling = 16
    public nonisolated static let transcriptSnapshotRowLimit = 80

    nonisolated static let chatTranscriptGroupByteBudget = 2 * 1024 * 1024

    func chatTranscriptSnapshots(for sessions: [ChatSession], api: NativeAgentEngine) async throws -> Data {
        guard !sessions.isEmpty else { return Data("[]".utf8) }
        var out: [MobileSnapshotBuilder.ChatSlice] = []
        var revisions: [String: TranscriptsFacade.PhoneTranscriptRevision] = [:]
        let exchanges: Result<[OtherRoomExchange], Error>
        do { exchanges = .success(try await api.mobileOtherRoomExchanges()) }
        catch { exchanges = .failure(error) }
        let receiptTitle = await api.mobileReceiptTitle()
        var used = 2
        for session in sessions {
            var snapshot = ChatTranscriptSnapshot(sessionId: session.id, messages: [], transcriptGeneration: nil)
            do {
                let (page, revision) = try await api.mobileChatMessages(sessionId: session.id, limit: Self.transcriptSnapshotRowLimit,
                    receiptTitle: receiptTitle)
                revisions[session.id] = revision
                snapshot = page
                snapshot.messages = await MobileSnapshotBuilder.shared.build { [messages = snapshot.messages] in
                    messages.map { row in
                        guard row.content.count > 6_000 else { return row }
                        var copy = row
                        copy.setExcerpt(String(row.content.prefix(6_000)), extent: .snapshotExcerpt)
                        return copy
                    }
                }
                let since = snapshot.messages.first.flatMap { UserDisplayFormatters.parseISOTimestamp($0.createdAt) }
                snapshot.otherRooms = try exchanges.get().filter { event in
                    event.sessionID != session.id && since.map { event.at >= $0 } == true
                }
            } catch {
                snapshot.readError = error.localizedDescription
            }
            let slice = try await MobileSnapshotBuilder.shared.chatSlice(snapshot)
            var candidates = out + [slice]
            var size = used + slice.bytes.count + (out.isEmpty ? 0 : 1)
            if size > Self.chatTranscriptGroupByteBudget {
                candidates = try await MobileSnapshotBuilder.shared.withoutChatPreviews(candidates)
                size = candidates.reduce(1) { $0 + 1 + $1.bytes.count }
            }
            guard size <= Self.chatTranscriptGroupByteBudget else { break }
            used = size
            out = candidates
        }
        do {
            let current = try await api.transcripts.phoneTranscriptRevisions(for: out.map(\.snapshot.sessionId))
            out = out.filter { slice in
                let snapshot = slice.snapshot
                if snapshot.readError != nil { return true }
                guard let before = revisions[snapshot.sessionId], let after = current[snapshot.sessionId] else { return false }
                return before == after
            }
        } catch {
            var unavailable: [MobileSnapshotBuilder.ChatSlice] = []
            for slice in out {
                var row = ChatTranscriptSnapshot(sessionId: slice.snapshot.sessionId, messages: [], transcriptGeneration: nil)
                row.readError = "Transcript generation is unavailable: \(error.localizedDescription)"
                unavailable.append(try await MobileSnapshotBuilder.shared.chatSlice(row))
            }
            out = unavailable
        }
        return try await MobileSnapshotBuilder.shared.chatWithinStatusBudget(out)
    }
}
